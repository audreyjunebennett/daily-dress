"""Local studio prototype: QML interaction, existing Python skin rendering.

Metadata lives in dev-workspace/styler. Game-approved looks can be prepared for Minecraft sync.
"""
from __future__ import annotations

import argparse
from functools import lru_cache
import colorsys
from collections import Counter
import hashlib
from datetime import datetime, timezone
import json
import os
import sys
from tempfile import NamedTemporaryFile, TemporaryDirectory
from bisect import bisect_right
from dataclasses import dataclass, replace
from pathlib import Path
from uuid import uuid4

from PIL import Image, ImageDraw
from PySide6.QtCore import QAbstractListModel, QModelIndex, QObject, Property, QRect, Qt, QThreadPool, QTimer, QUrl, Signal, Slot
from PySide6.QtGui import QColor, QIcon, QImage
from PySide6.QtQml import QQmlApplicationEngine
from PySide6.QtQuick import QQuickImageProvider, QQuickWindow
from PySide6.QtWidgets import QApplication, QColorDialog, QFileDialog, QMessageBox

from skin_styler_core import (
    apply_category_overrides, classify_skin_categories,
    install_generated_wardrobe, is_eye_feature_coordinate, make_face_template, normalize_skin, parse_hex_color, recommended_hair_tolerance,
    cuboid_face_boxes, player_uv_parts, render_front_face, render_player_3d, representative_hair_color, resolve_skin_model,
)
from eye_designer import mirrored_eye_coordinate
from pixel_category_editor import CATEGORY_COLORS
from studio_eyes import (
    EYE_MATERIALS, EYE_TOOLS, design_eyes, eye_canvas, eye_coordinates, eye_template, freeze_eye_template,
)
from studio_preview import (
    DEFAULT_STYLE, PreviewJob, PreviewRenderer, PreviewRequest, ViewportFrames, clean_style, game_look_digest, pil_to_qimage, reference_skin_tone,
)
from wardrobe_picker import PickerState, STATUSES


@lru_cache(maxsize=2)
def mirrored_skin_pixels(slim):
    parts = player_uv_parts(slim)
    mirrored = {}
    for part, opposite in zip(parts, (0, 1, 3, 2, 5, 4)):
        _, base, outer, width, depth, height = part
        for origin, destination in zip((base, outer), parts[opposite][1:3]):
            target = cuboid_face_boxes(destination, width, depth, height)
            for face, (left, top, right, bottom) in cuboid_face_boxes(origin, width, depth, height).items():
                other = {"left": "right", "right": "left"}.get(face, face)
                _, target_top, target_right, _ = target[other]
                for y in range(top, bottom):
                    for x in range(left, right):
                        mirrored[x, y] = (target_right - 1 - (x - left), target_top + y - top)
    return mirrored


def cuboid_fill_seams(boxes, width, depth, height):
    """Map edge pixels to their neighbors on the folded Minecraft skin."""
    w, d, h = width, depth, height
    # UV corners in top-left, top-right, bottom-right, bottom-left order.
    corners = {
        "right": ((w,h,d), (w,h,0), (w,0,0), (w,0,d)),
        "front": ((0,h,d), (w,h,d), (w,0,d), (0,0,d)),
        "left": ((0,h,0), (0,h,d), (0,0,d), (0,0,0)),
        "back": ((w,h,0), (0,h,0), (0,0,0), (w,0,0)),
        "top": ((0,h,d), (w,h,d), (w,h,0), (0,h,0)),
        "bottom": ((0,0,0), (w,0,0), (w,0,d), (0,0,d)),
    }
    segments = {}
    neighbors = {}
    for face, (left, top, right, bottom) in boxes.items():
        tl, tr, br, bl = corners[face]
        edges = (
            (tl, tr, [(x, top) for x in range(left, right)]),
            (bl, br, [(x, bottom - 1) for x in range(left, right)]),
            (tl, bl, [(left, y) for y in range(top, bottom)]),
            (tr, br, [(right - 1, y) for y in range(top, bottom)]),
        )
        for first, last, pixels in edges:
            if first > last:
                first, last = last, first
                pixels.reverse()
            edge = (first, last)
            other = segments.pop(edge, None)
            if other is None:
                segments[edge] = pixels
            else:
                for a, b in zip(other, pixels):
                    neighbors.setdefault(a, []).append(b)
                    neighbors.setdefault(b, []).append(a)
    return neighbors


@dataclass(frozen=True)
class Skin:
    path: Path
    relative: str
    look_name: str = ""

    @property
    def name(self):
        return self.look_name or self.path.stem.replace("_", " ")


class WardrobeModel(QAbstractListModel):
    """Filters add/remove rows in place; only a source change resets the list."""
    names = ("skinName", "skinStatus", "category", "thumbnail", "isReference", "skinFilename")

    def __init__(self, studio):
        super().__init__(studio)
        self.studio = studio
        self.indexes = []

    def roleNames(self):
        return {int(Qt.UserRole) + i: name.encode() for i, name in enumerate(self.names)}

    def rowCount(self, parent=QModelIndex()):
        return 0 if parent.isValid() else len(self.indexes)

    def data(self, index, role):
        if not index.isValid() or not 0 <= index.row() < len(self.indexes):
            return None
        entry = self.indexes[index.row()]
        skin = self.studio.all_skins[entry]
        details = self.studio.picker.get(skin.relative)
        values = (skin.name, details["status"], details["tag"],
                  self.studio.thumbnail_source(entry),
                  skin.relative == self.studio.reference_relative, skin.path.name)
        offset = role - int(Qt.UserRole)
        return values[offset] if 0 <= offset < len(values) else None

    def replace(self, indexes, force=False, refresh=True):
        if force:
            self.beginResetModel()
            self.indexes = list(indexes)
            self.endResetModel()
            return
        wanted = set(indexes)
        for row in range(len(self.indexes) - 1, -1, -1):
            if self.indexes[row] not in wanted:
                self.beginRemoveRows(QModelIndex(), row, row)
                self.indexes.pop(row)
                self.endRemoveRows()
        for row, entry in enumerate(indexes):
            if row >= len(self.indexes) or self.indexes[row] != entry:
                self.beginInsertRows(QModelIndex(), row, row)
                self.indexes.insert(row, entry)
                self.endInsertRows()
        if refresh and self.indexes:
            self.dataChanged.emit(self.index(0), self.index(len(self.indexes) - 1), [])

    def refresh_entry(self, entry, roles=("skinStatus", "category")):
        if entry in self.indexes:
            index = self.index(self.indexes.index(entry))
            self.dataChanged.emit(index, index, [int(Qt.UserRole) + self.names.index(role) for role in roles])


class SkinImages(QQuickImageProvider):
    def __init__(self, studio):
        super().__init__(QQuickImageProvider.ImageType.Image)
        self.studio = studio
        self.cache = {}

    def requestImage(self, identifier, size, requested_size):
        parts = identifier.split("/")
        try:
            if parts[0] in ("stage", "original"):
                image = self.studio.stage_image(original=parts[0] == "original")
            elif parts[0] == "styled-face":
                image = self.studio._frames[2] if self.studio._frames and len(self.studio._frames) > 2 else QImage()
            elif parts[0] in ("editor", "styled-atlas"):
                image = self.studio._editor_image if parts[0] == "editor" else self.studio._styled_atlas
                if len(parts) == 6 and not image.isNull():
                    x, y, width, height = map(int, parts[2:])
                    scale = image.width() // 64
                    image = image.copy(x * scale, y * scale, width * scale, height * scale)
            elif parts[0] == "face":
                with Image.open(self.studio.all_skins[int(parts[-1])].path) as source:
                    image = pil_to_qimage(render_front_face(source, scale=8))
            else:
                entry = int(parts[-1])
                model = parts[-2]
                key = (self.studio.source_revision, entry, model)
                if key not in self.cache:
                    if len(self.cache) > 400:
                        self.cache.clear()
                    with Image.open(self.studio.all_skins[entry].path) as source:
                        self.cache[key] = pil_to_qimage(render_player_3d(
                            source, scale=4, slim=resolve_skin_model(source, model) == "slim"))
                image = self.cache[key]
        except (OSError, ValueError, IndexError, AttributeError):
            image = QImage()
        if size is not None:
            size.setWidth(image.width())
            size.setHeight(image.height())
        return image


class StudioBridge(QObject):
    selectionChanged = Signal()
    armModelChanged = Signal()
    statusChanged = Signal()
    filtersChanged = Signal()
    categoriesChanged = Signal()
    shadingBasesChanged = Signal()
    previewChanged = Signal()
    historyChanged = Signal()
    idleAnimationsChanged = Signal()
    undoBoundaryRequested = Signal(str, str)
    gameApprovalChanged = Signal()
    styleChanged = Signal()
    renderStateChanged = Signal()
    reviewChanged = Signal()
    viewportPacketChanged = Signal()
    previewYawChanged = Signal()
    editorChanged = Signal()
    materialsChanged = Signal()

    def __init__(self, source=None, state_directory=None, viewport_path=None):
        super().__init__()
        self.selectionChanged.connect(self.armModelChanged.emit)
        self.state_directory = state_directory or Path(__file__).resolve().parents[1] / "dev-workspace" / "styler"
        self.settings_path = self.state_directory / "studio-state.json"
        try:
            settings = json.loads(self.settings_path.read_text(encoding="utf-8"))
            self.settings = settings if isinstance(settings, dict) else {}
        except (OSError, ValueError):
            self.settings = {}
        for key in ("references", "styles", "eyeDesigns", "savedPalettes"):
            if not isinstance(self.settings.get(key), dict):
                self.settings[key] = {}
        saved_source = self.settings.get("source")
        starter_source = Path(__file__).resolve().parents[1] / "starter-wardrobe" / "skins"
        default_source = starter_source if starter_source.is_dir() else Path.home() / "Pictures" / "Skins"
        self.source = source or (Path(saved_source) if isinstance(saved_source, str) and saved_source else default_source)
        self.all_skins = []
        self.visible_indexes = []
        self.current_visible_index = -1
        self.source_revision = 0
        self.reference_relative = ""
        self._search = self._status_filter = self._tag_filter = ""
        self._pending_cross_skin_undo = None
        self._favorite_eye_original = None
        self._favorite_eye_name = ""
        self._favorite_eye_undo = []
        self._favorite_eye_redo = []
        self._review_mode = False
        self._review_origin = None
        self._review_remaining = 0
        self._held_relative = None
        self._stage_version = 0
        self._yaw = 25.0
        self._viewport_path = viewport_path
        self._viewport_packet = ""
        self._viewport_edit_session = 0
        self._viewport_preview_active = False
        self._status = "Local studio"
        self._undo, self._redo = [], []
        self._updating_model = False
        self.options = clean_style({})
        self._hair_hsl = (0, 0, 0)
        self._reference_hair = ""
        self._reference_skin = ""
        self._style_edit_before = None
        self._editor_mode = ""
        self._editor_version = 0
        self._editor_image = QImage()
        self._editor_error = ""
        self._editor_texture = self._editor_auto = None
        self._editor_relative = None
        self._style_relative = None
        self._skin_style_dirty = False
        self._editor_filter = "all"
        self._editor_corrections = {}
        self._texture_drafts = {}
        self._copied_texture_parts = None
        self._texture_history = {}
        self._close_draft_keys = []
        self._settings_save_failed = False
        self._texture_stroke = None
        self._texture_painting = False
        self._texture_color = "#E9A7C8"
        self._texture_recent_colors = [self._texture_color]
        self._texture_skin_colors = []
        self._stroke_before = self._stroke_last = None
        self._material_cache = None
        self._eye_cache = None
        self._sampling_color = ""
        self._material_counts = {}
        self._inspect_materials = False
        self._extra_hsl = {}
        self._frames = None
        self._styled_atlas = QImage()
        self._game_preview_digest = ""
        self._render_revision = 0
        self._render_busy = False
        self._render_error = ""
        self._pending_preview = None
        self._closed = False
        self._renderer = PreviewRenderer()
        self._game_renderer = PreviewRenderer()
        self._pool = QThreadPool(self)
        self._pool.setMaxThreadCount(1)
        self._active_job = None
        self.model = WardrobeModel(self)
        self._preview_timer = QTimer(self)
        self._preview_timer.setSingleShot(True)
        self._preview_timer.setInterval(24)
        self._preview_timer.timeout.connect(self._refresh_preview)
        self._materials_timer = QTimer(self)
        self._materials_timer.setSingleShot(True)
        self._materials_timer.setInterval(100)
        self._materials_timer.timeout.connect(self._refresh_material_counts)
        self._save_timer = QTimer(self)
        self._save_timer.setSingleShot(True)
        self._save_timer.setInterval(300)
        self._save_timer.timeout.connect(self._save_settings)
        self._game_sync_timer = QTimer(self)
        self._game_sync_timer.setSingleShot(True)
        self._game_sync_timer.setInterval(650)
        self._game_sync_timer.timeout.connect(self._sync_game_roster)
        self.load_source(self.source)

    @Property(QObject, constant=True)
    def wardrobe(self):
        return self.model

    @Property(int, notify=selectionChanged)
    def selectedIndex(self):
        return self.current_visible_index

    @Property(bool, notify=selectionChanged)
    def hasSkins(self):
        return bool(self.visible_indexes)

    @Property(str, notify=selectionChanged)
    def selectedName(self):
        skin = self.current_skin()
        if not skin and self._review_mode:
            return "All caught up!" if self.all_skins else "No skins to review yet"
        return skin.name if skin else "Your wardrobe awaits"

    @Slot(str, result=str)
    def renameSelectedSkin(self, name):
        name = name.strip()
        skin = self.current_skin()
        if not skin or not name or len(name) > 120 or not name.isprintable():
            return "Enter a name between 1 and 120 characters."
        if skin.name == name:
            return ""
        try:
            self.picker.set_display_name(skin.relative, name)
        except OSError:
            return "Couldn’t save the name. Check folder access."
        entry = self.visible_indexes[self.current_visible_index]
        renamed = replace(skin, look_name=name)
        self.all_skins[entry] = renamed
        self._hold_if_filtered(renamed, self.picker.get(skin.relative))
        self.apply_filters(preferred=skin.relative)
        self.model.refresh_entry(entry, ("skinName",))
        self.selectionChanged.emit()
        self.shadingBasesChanged.emit()
        return ""

    def thumbnail_source(self, entry):
        model = self.picker.model(self.all_skins[entry].relative)
        return f"image://skins/thumb/{self.source_revision}/{model}/{entry}"

    @Property("QVariantMap", notify=selectionChanged)
    def pixelNeighbors(self):
        if self.current_visible_index < 0:
            return {}
        neighbors = {}
        for name, offset in (("previous", -1), ("next", 1)):
            index = self.current_visible_index + offset
            if 0 <= index < len(self.visible_indexes):
                entry = self.visible_indexes[index]
                neighbors[name] = {"name": self.all_skins[entry].name, "thumbnail": self.thumbnail_source(entry)}
        return neighbors

    @Property(str, notify=selectionChanged)
    def styleSkinKey(self):
        return f"{self.source_revision}:{self._style_relative}" if self._style_relative else ""

    @Property(str, notify=selectionChanged)
    def selectedSkinKey(self):
        skin = self.current_skin()
        return skin.relative if skin else ""

    @Property(str, notify=armModelChanged)
    def selectedArmModel(self):
        skin = self.current_skin()
        return self.picker.model(skin.relative) if skin else "auto"

    @Property(str, notify=armModelChanged)
    def selectedMeta(self):
        skin = self.current_skin()
        if not skin:
            if self._review_mode and self.all_skins:
                return "Every skin has a decision. Your wardrobe is all sorted!"
            return "No skins match" if self.all_skins else "Choose a wardrobe folder to begin"
        try:
            with Image.open(skin.path) as image:
                model = "Slim" if resolve_skin_model(image, self.selectedArmModel) == "slim" else "Regular"
        except (OSError, ValueError):
            model = "Unavailable"
        return f"{model} · {self.current_visible_index + 1} of {len(self.visible_indexes)}"

    @Property(str, notify=selectionChanged)
    def selectedStatus(self):
        skin = self.current_skin()
        return self.picker.get(skin.relative)["status"] if skin else ""

    @Property(str, notify=selectionChanged)
    def selectedTag(self):
        skin = self.current_skin()
        return self.picker.get(skin.relative)["tag"] if skin else "other"

    @Property(str, notify=previewChanged)
    def stageSource(self):
        return f"image://skins/stage/{self._stage_version}" if self._frames else ""

    @Property(str, notify=previewChanged)
    def styledAtlasSource(self):
        return f"image://skins/styled-atlas/{self._stage_version}" if self._frames else ""

    @Property(str, notify=previewChanged)
    def originalSource(self):
        return f"image://skins/original/{self._stage_version}" if self._frames else ""

    @Property(str, notify=previewChanged)
    def styledFaceSource(self):
        return f"image://skins/styled-face/{self._stage_version}" if self._frames and len(self._frames) > 2 else ""

    @Property(bool, notify=renderStateChanged)
    def previewBusy(self):
        return self._render_busy

    @Property(str, notify=renderStateChanged)
    def previewError(self):
        return self._render_error

    @Property(bool, constant=True)
    def viewportAvailable(self):
        return self._viewport_path is not None

    @Property(QUrl, constant=True)
    def viewportUrl(self):
        return QUrl.fromLocalFile(str(self._viewport_path)) if self.viewportAvailable else QUrl()

    @Property(str, notify=viewportPacketChanged)
    def viewportPacket(self):
        return self._viewport_packet

    @Property(float, notify=previewYawChanged)
    def previewYaw(self):
        return self._yaw

    def _viewport_token(self):
        if not self.viewportAvailable or not self.current_skin():
            return ""
        return f"{self.source_revision}:{self.visible_indexes[self.current_visible_index]}:{self._viewport_edit_session}"

    def _set_viewport_packet(self, packet):
        if self._viewport_packet != packet:
            self._viewport_packet = packet
            self.viewportPacketChanged.emit()

    @Slot(bool)
    def useViewportPreview(self, active):
        previous = self._viewport_preview_active
        self._viewport_preview_active = active
        if previous and not active:
            self._refresh_preview()

    @Slot(str, result=bool)
    def acceptsViewportEdits(self, token):
        return bool(token and token == self._viewport_token() and self._editor_mode == "pixels"
                    and self._editor_texture is not None and not self.samplingColor and not self._closed)

    @Slot(str, "QVariantList", str, bool)
    @Slot(str, "QVariantList", str, bool, str)
    def paintViewportCells(self, token, cells, material, restore, mode="recolor"):
        if not self.acceptsViewportEdits(token) or material not in CATEGORY_COLORS:
            return
        # Hit-testing samples a stroke on the model's surface. Joining two
        # UVs with a straight line could cross into an unrelated atlas tile.
        indexes = [int(cell) for cell in cells[:128]
                   if type(cell) in (int, float) and 0 <= cell < 4096 and cell == int(cell)]
        points = [(cell % 64, cell // 64) for cell in indexes]
        self._stroke_last = None
        self._paint_pixels(points, material, restore, mode)

    @Slot(str, int, int, str, str, bool)
    def fillViewportRegion(self, token, x, y, layer, mode, wrap):
        if self.acceptsViewportEdits(token):
            self.fillTextureRegion(x, y, layer, mode, wrap)

    @Slot(str)
    def endViewportStroke(self, token):
        if self.acceptsViewportEdits(token):
            self.endPixelStroke()

    @Property("QVariantMap", notify=styleChanged)
    def styleOptions(self):
        hue, saturation, lightness = self._hair_hsl
        skin_color = self._reference_skin if self.options["skinMode"] == "reference" else self.options["skinColor"]
        return {**self.options, "hairColor": self._effective_hair_color(), "skinColor": skin_color or self.options["skinColor"],
                "hairTargetAvailable": self.options["hairMode"] == "custom" or bool(self._reference_hair),
                "skinTargetAvailable": bool(skin_color),
                "hairHue": hue, "hairSaturation": saturation, "hairLightness": lightness}

    @Property("QVariantMap", notify=styleChanged)
    def colorChannels(self):
        result = {}
        for name in ("skinColor", "outfitColor", "accessoryColor", *EYE_MATERIALS.values()):
            value = self.eyeColors.get(name, "") if name in EYE_MATERIALS.values() else self.styleOptions[name]
            hsl = self._extra_hsl.get(name)
            if hsl is None:
                hsl = self._hex_hsl(value) if value else (0, 0, 0)
            result[name] = dict(zip(("hue", "saturation", "lightness"), hsl))
        return result

    @Property(bool, notify=styleChanged)
    def hasReference(self):
        return self.reference_skin() is not None

    @Property(str, notify=styleChanged)
    def referenceHairColor(self):
        return self._reference_hair

    @Property(str, notify=styleChanged)
    def referenceSkinColor(self):
        return self._reference_skin

    @Property(str, notify=styleChanged)
    def referenceFaceSource(self):
        skin = self.reference_skin()
        return f"image://skins/face/{self.source_revision}/{self.all_skins.index(skin)}" if skin else ""

    @Property(str, notify=statusChanged)
    def statusText(self):
        return self._status

    @Property(str, notify=statusChanged)
    def wardrobeName(self):
        return self.source.name or "Wardrobe"

    @Property(str, notify=statusChanged)
    def wardrobeInfo(self):
        return f"{len(self.all_skins)} skins · local studio"

    @Property(str, notify=statusChanged)
    def referenceName(self):
        skin = self.reference_skin()
        return skin.name if skin else "No reference yet"

    @Property(str, notify=styleChanged)
    def referenceFilename(self):
        skin = self.reference_skin()
        return skin.path.name if skin else ""

    @Property(str, notify=statusChanged)
    def referenceSource(self):
        skin = self.reference_skin()
        return self.thumbnail_source(self.all_skins.index(skin)) if skin else ""

    @Property(str, notify=filtersChanged)
    def statusFilter(self):
        return self._status_filter

    @Property(str, notify=filtersChanged)
    def tagFilter(self):
        return self._tag_filter

    @Property(bool, notify=reviewChanged)
    def reviewMode(self):
        return self._review_mode

    @Property(int, notify=reviewChanged)
    def reviewRemaining(self):
        return self._review_remaining

    @Property(int, notify=reviewChanged)
    def reviewReviewed(self):
        return len(self.all_skins) - self._review_remaining

    @Property(bool, notify=selectionChanged)
    def selectionHeld(self):
        return self._held_relative is not None

    @Property(bool, notify=historyChanged)
    def canUndo(self):
        if self._favorite_eye_original is not None:
            return bool(self._favorite_eye_undo)
        if self.texturePainting:
            return bool(self._texture_history.get((self.source, self._editor_relative), ([], []))[0])
        return bool(self._undo)

    @Property(bool, notify=historyChanged)
    def canRedo(self):
        if self._favorite_eye_original is not None:
            return bool(self._favorite_eye_redo)
        if self.texturePainting:
            return bool(self._texture_history.get((self.source, self._editor_relative), ([], []))[1])
        return bool(self._redo)

    def current_skin(self):
        return self.all_skins[self.visible_indexes[self.current_visible_index]] if 0 <= self.current_visible_index < len(self.visible_indexes) else None

    def reference_skin(self):
        return next((skin for skin in self.all_skins if skin.relative == self.reference_relative), None)

    def load_source(self, source):
        self.closeEditor()
        self.endStyleEdit()
        if hasattr(self, "picker"):
            self.flush()
        self.source = source.resolve()
        self.source_revision += 1
        self._review_mode = False
        self._review_origin = self._held_relative = None
        self.all_skins = []
        if self.source.is_dir():
            for path in sorted(self.source.rglob("*"), key=lambda p: (p.name.casefold(), str(p))):
                if path.suffix.lower() != ".png":
                    continue
                try:
                    with Image.open(path) as image:
                        normalize_skin(image)
                    self.all_skins.append(Skin(path, path.relative_to(self.source).as_posix()))
                except (OSError, ValueError):
                    continue
        self.picker = PickerState(self.source, state_directory=self.state_directory)
        self.categoriesChanged.emit()
        originals = {skin.relative: skin.path for skin in self.all_skins}
        self.all_skins.extend(Skin(originals[look["source"]], relative, look["name"])
                              for relative, look in self.picker.looks() if look["source"] in originals)
        self.all_skins = [
            replace(skin, look_name=self.picker.display_name(skin.relative) or skin.look_name)
            for skin in self.all_skins
        ]
        self.shadingBasesChanged.emit()
        references = self.settings.get("references", {})
        self.reference_relative = references.get(str(self.source), "") if isinstance(references, dict) else ""
        if not isinstance(self.reference_relative, str):
            self.reference_relative = ""
        self._style_relative = None
        self._skin_style_dirty = False
        self.options = clean_style({})
        self._read_reference()
        self._migrate_wardrobe_styles()
        self._recover_legacy_game_snapshots()
        self._freeze_shared_reference()
        self._undo.clear()
        self._redo.clear()
        self.current_visible_index = -1
        self._updating_model = True
        self.model.replace([], force=True)
        self._updating_model = False
        self.apply_filters()
        self.historyChanged.emit()
        self.statusChanged.emit()
        self.styleChanged.emit()
        self.gameApprovalChanged.emit()
        self._schedule_game_sync()

    def _migrate_wardrobe_styles(self):
        if self.settings.get("styleScopeVersion") == 1:
            return
        recent = []
        wardrobe = str(self.source)
        for source, legacy in sorted(self.settings["styles"].items(), key=lambda item: item[0] != wardrobe):
            old = clean_style(legacy)
            for material in ("outfit", "accessory", "hair", "skin"):
                key = material + "Color"
                if old[material + "Enabled"] or old[key] != DEFAULT_STYLE[key]:
                    reference_tone = self._reference_skin if source == wardrobe and material == "skin" else ""
                    recent.append(reference_tone if old["skinMode"] == "reference" and reference_tone else old[key])
            recent.extend(old[key] for key in EYE_MATERIALS.values() if old[key])
        self.settings["recentColors"] = list(dict.fromkeys(recent + self.recentColors))[:6]
        self.settings["styleScopeVersion"] = 1
        if self.settings["styles"]:
            self._schedule_save()

    def _freeze_shared_reference(self):
        reference = self.reference_skin()
        if reference is None:
            return
        try:
            with Image.open(reference.path) as source:
                reference_texture, _ = normalize_skin(source)
        except (OSError, ValueError):
            return
        reference_template = eye_template(reference_texture, {})
        reference_tone = reference_skin_tone(reference_texture, reference_template)
        old_entries = self.picker.source_data.copy()
        for skin in self.all_skins:
            options = clean_style({
                "hairEnabled": True, "skinEnabled": True, **(self.picker.style(skin.relative) or {})
            })
            if options["hairMode"] == "reference":
                options["hairMode"] = "custom"
                if self._reference_hair:
                    options["hairColor"] = self._reference_hair
                else:
                    options["hairEnabled"] = False
            eye_source = options["eyeReference"]
            uses_shared_eyes = options["eyesEnabled"] and eye_source in ("", reference.relative)
            shared_template = None
            if uses_shared_eyes:
                shared_template = eye_template(reference_texture, options) if options["eyeBase"] else reference_template
            if options["skinMode"] == "reference":
                options["skinMode"] = "custom"
                tone = shared_template.skin_color if reference_tone and shared_template and not eye_source else reference_tone
                if tone:
                    options["skinColor"] = "#%02X%02X%02X" % tone
                else:
                    options["skinEnabled"] = False
            if shared_template is not None:
                options["eyeBase"] = freeze_eye_template(shared_template)
                options["eyeReference"] = "@saved:" + reference.name + " eyes"
            self.picker.stage_style(skin.relative, options)
        try:
            self.picker.save()
        except OSError:
            self.picker.source_data.clear()
            self.picker.source_data.update(old_entries)
            self._status = "Couldn’t migrate shared styles — check folder access"
            return
        self.reference_relative = ""
        self._read_reference()
        self._schedule_save()

    def _matches_browsing(self, skin, details):
        status = details["status"]
        if self._status_filter == "gameApproved":
            if not self._is_game_eligible(skin) or not self._has_game_snapshot(skin):
                return False
        elif self._status_filter == "kept":
            if status not in ("keep", "favorite"):
                return False
        elif self._status_filter:
            if status != self._status_filter:
                return False
        elif status == "remove":
            return False
        query = self._search.casefold()
        return (any(query in label.casefold() for label in (skin.relative, skin.name, skin.path.name))
                and (not self._tag_filter or self._tag_filter in self.picker.tags(skin.relative)))

    def apply_filters(self, *, preferred=None, fallback=None, advance_after=None, changed_relative=None, keep_pixels=False):
        self.endPixelStroke()
        keep_pixels = keep_pixels or self._browsing_in_pixel_editor()
        selected = self.current_skin()
        previous = self.current_visible_index if fallback is None else fallback
        self.visible_indexes = []
        remaining = 0
        changed_entry = None
        reviewed_approvals = self._game_approvals()
        for index, skin in enumerate(self.all_skins):
            details = self.picker.get(skin.relative)
            is_unsorted = details["status"] == "unsorted" and skin.relative not in reviewed_approvals
            remaining += is_unsorted
            if skin.relative == changed_relative:
                changed_entry = index
            show = is_unsorted if self._review_mode else (
                self._matches_browsing(skin, details) or skin.relative == self._held_relative)
            if show:
                self.visible_indexes.append(index)
        if keep_pixels and selected and not self.visible_indexes and not self._review_mode:
            # Keep the open skin available while a search has no matches.
            self._held_relative = selected.relative
            self.visible_indexes.append(self.all_skins.index(selected))
        self._review_remaining = remaining
        if advance_after is not None and self.visible_indexes:
            self.current_visible_index = bisect_right(self.visible_indexes, advance_after) % len(self.visible_indexes)
        else:
            target = preferred if preferred is not None else selected.relative if selected else None
            self.current_visible_index = next((
                position for position, entry in enumerate(self.visible_indexes) if self.all_skins[entry].relative == target
            ), min(max(previous, 0), len(self.visible_indexes) - 1))
        self._updating_model = True
        self.model.replace(self.visible_indexes, refresh=False)
        self.model.refresh_entry(changed_entry)
        self._updating_model = False
        self._selection_for_editor(keep_pixels=keep_pixels)
        self.selectionChanged.emit()
        self.reviewChanged.emit()
        if changed_relative is None or self.current_skin() != selected:
            self._refresh_preview()

    @Slot()
    def toggleReview(self):
        if self._editor_mode and not self._browsing_in_pixel_editor():
            return
        skin = self.current_skin()
        self._held_relative = None
        if self._review_mode:
            relative, index = self._review_origin
            self._review_mode = False
            self._review_origin = None
            self.apply_filters(preferred=relative, fallback=index)
        else:
            self._review_origin = (skin.relative if skin else None, self.current_visible_index)
            self._review_mode = True
            self.apply_filters(fallback=0)

    def stage_image(self, original=False):
        return self._frames[0 if original else 1] if self._frames else QImage()

    def _refresh_preview(self):
        if self._closed:
            return
        self._render_revision += 1
        self._game_preview_digest = ""
        skin = self.current_skin()
        if not skin:
            self._pending_preview = self._frames = None
            self._set_viewport_packet("")
            self.previewChanged.emit()
            self.gameApprovalChanged.emit()
            return
        self._pending_preview = self._preview_request(skin, editing=True)
        if not self._render_busy:
            self._start_preview()

    def _preview_request(self, skin, *, editing=False):
        reference = self.reference_skin()
        options = self.options if skin.relative == self._style_relative else clean_style(
            {"hairEnabled": bool(reference), "skinEnabled": bool(reference), **(self.picker.style(skin.relative) or {})}
        )
        if not editing and self._favorite_eye_original is not None and skin.relative == self._style_relative:
            options = self._favorite_eye_original["options"]
        details = self.picker.details(skin.relative)
        base_key = options.get("shadingBase")
        if base_key and self.picker.is_shading_base(base_key):
            base = next((entry for entry in self.all_skins if entry.relative == base_key and entry != skin), None)
            if base and base.path.is_file():
                details["shadingPath"] = str(base.path)
                details["shadingModel"] = self.picker.model(base.relative)
        if editing and self.texturePainting:
            draft = self._texture_drafts.get((self.source, skin.relative), self._editor_texture)
            details["textureDraft"] = draft.tobytes().hex()
        use_reference_hair = options["hairMode"] == "reference"
        return PreviewRequest(
            self._render_revision, skin.path, reference.path if reference else None,
            {**options, "hairColor": (self._reference_hair if use_reference_hair else "") or options["hairColor"],
             "hairEnabled": options["hairEnabled"] and (not use_reference_hair or bool(self._reference_hair))},
            details,
            self._active_corrections(skin) if editing else self.picker.get_corrections(skin.relative), self._yaw,
            self._eye_source_path(options) if options["eyeReference"] else None,
            editing and self._editor_mode == "eyes", self._viewport_token() if editing else "")

    def _game_approvals(self):
        return self.settings.setdefault("gameApprovals", {}).setdefault(str(self.source), {})

    def _game_look(self, skin):
        _, texture, slim = self._game_renderer.textures(self._preview_request(skin))
        model = "slim" if slim else "classic"
        digest = game_look_digest(texture, slim)
        return texture, model, digest

    def _snapshot_path(self, digest):
        if isinstance(digest, str) and len(digest) == 64 and all(char in "0123456789abcdef" for char in digest):
            return self.state_directory / "approved-skins" / (digest + ".png")
        return None

    def _has_game_snapshot(self, skin):
        path = self._snapshot_path(self._game_approvals().get(skin.relative))
        return bool(path and path.is_file())

    @staticmethod
    def _game_export_path(relative):
        if relative.startswith("@look:"):
            return "looks/" + hashlib.sha256(relative.encode("utf-8")).hexdigest() + ".png"
        return relative

    def _write_game_snapshot(self, texture, digest):
        path = self._snapshot_path(digest)
        path.parent.mkdir(parents=True, exist_ok=True)
        temporary = path.with_name(f"{path.stem}.{uuid4().hex}.tmp")
        try:
            texture.save(temporary, format="PNG")
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)

    def _read_game_snapshot(self, path, digest):
        with Image.open(path) as image:
            texture, _ = normalize_skin(image)
        for model, slim in (("classic", False), ("slim", True)):
            if game_look_digest(texture, slim) == digest:
                return texture, model
        raise ValueError("Stored pixels do not match the approved look.")

    def _recover_legacy_game_snapshots(self):
        approvals = self._game_approvals()
        if not approvals:
            return
        profile = self.gameSyncProfile
        outbox = Path(profile) / "config" / "daily-dress" / "sync-outbox" if profile else None
        for skin in self.all_skins:
            digest = approvals.get(skin.relative)
            path = self._snapshot_path(digest)
            if path is None or path.is_file():
                continue
            if outbox:
                try:
                    texture, _ = self._read_game_snapshot(outbox / self._game_export_path(skin.relative), digest)
                    self._write_game_snapshot(texture, digest)
                    continue
                except (OSError, ValueError):
                    pass
            try:
                texture, _, current = self._game_look(skin)
                if current == digest:
                    self._write_game_snapshot(texture, digest)
            except (OSError, ValueError):
                pass

    def _game_approval(self, skin):
        if self.picker.is_shading_base(skin.relative):
            return "shadingBase"
        saved = self._game_approvals().get(skin.relative)
        if not saved:
            return ""
        if not self._has_game_snapshot(skin):
            return "review"
        try:
            return "approved" if self._game_look(skin)[2] == saved else "changes"
        except (OSError, ValueError):
            return "changes"

    def _can_approve_in_current_view(self):
        return not self._editor_mode or (self._browsing_in_pixel_editor() and not self.texturePainting)

    @Property(str, notify=gameApprovalChanged)
    def gameApproval(self):
        skin = self.current_skin()
        return self._game_approval(skin) if skin and self._can_approve_in_current_view() else ""

    @Slot()
    def approveForGame(self):
        skin = self.current_skin()
        if (not skin or not self._can_approve_in_current_view() or self.previewBusy or self._render_error
                or not self._is_game_eligible(skin)):
            return
        try:
            texture, _, digest = self._game_look(skin)
            if digest != self._game_preview_digest:
                self._refresh_preview()
                return
            self._write_game_snapshot(texture, digest)
            self._set_game_approval(skin.relative, digest)
        except (OSError, ValueError):
            self._status = "Couldn’t save this game look"
            self.statusChanged.emit()

    @Slot()
    def removeGameApproval(self):
        skin = self.current_skin()
        if skin and self._can_approve_in_current_view():
            self._set_game_approval(skin.relative, None)

    def _set_game_approval(self, relative, digest):
        approvals = self._game_approvals()
        previous = approvals.get(relative)
        if digest:
            approvals[relative] = digest
        else:
            approvals.pop(relative, None)
        if not self._save_settings():
            if previous:
                approvals[relative] = previous
            else:
                approvals.pop(relative, None)
        if self._review_mode or self._status_filter == "gameApproved":
            self.apply_filters()
        self.gameApprovalChanged.emit()

    def _is_game_eligible(self, skin):
        return self.picker.get(skin.relative)["status"] != "remove" and not self.picker.is_shading_base(skin.relative)

    def _approved_game_skins(self):
        return [skin for skin in self.all_skins if self._is_game_eligible(skin) and self._has_game_snapshot(skin)]

    def prepare_game_sync(self, outbox, skins):
        outbox = outbox.resolve()
        if outbox.is_relative_to(self.source) or self.source.is_relative_to(outbox):
            raise ValueError("Choose a sync outbox separate from your source wardrobe.")
        with TemporaryDirectory() as temporary:
            folder = Path(temporary)
            metadata = {}
            for skin in skins:
                digest = self._game_approvals().get(skin.relative)
                path = self._snapshot_path(digest)
                if path is None:
                    raise ValueError("Couldn’t find an approved snapshot.")
                texture, model = self._read_game_snapshot(path, digest)
                relative = self._game_export_path(skin.relative)
                destination = folder / relative
                destination.parent.mkdir(parents=True, exist_ok=True)
                texture.save(destination, format="PNG")
                details = self.picker.get(skin.relative)
                metadata[relative] = {
                    "status": details["status"], "favorite": details["status"] == "favorite",
                    "tags": self.picker.tags(skin.relative), "model": model,
                    "approvedVersion": model + ":" + hashlib.sha256(destination.read_bytes()).hexdigest(),
                }
            manifest = "daily-dress-wardrobe.json"
            (folder / manifest).write_text(
                json.dumps({"approvedOnly": True, "skins": metadata}, indent=2, sort_keys=True), encoding="utf-8"
            )
            existing = {path.relative_to(outbox).as_posix() for path in outbox.rglob("*")
                        if path.is_file() and path.suffix.lower() == ".png"}
            if (existing == set(metadata) and (outbox / manifest).is_file()
                    and all((outbox / name).read_bytes() == (folder / name).read_bytes()
                            for name in (manifest, *metadata))):
                return False
            install_generated_wardrobe(folder, outbox, allow_empty=True)
            return True

    @Property(str, notify=gameApprovalChanged)
    def gameSyncProfile(self):
        connection = self.settings.get("gameSync", {})
        if isinstance(connection, dict) and connection.get("source") == str(self.source):
            return connection.get("profile") or ""
        return ""

    @Property(str, notify=gameApprovalChanged)
    def gameSyncName(self):
        return Path(self.gameSyncProfile).name if self.gameSyncProfile else "Not linked"

    @Property(bool, notify=idleAnimationsChanged)
    def idleAnimations(self):
        return self.settings.get("idleAnimations", True) is True

    @Slot(bool)
    def setIdleAnimations(self, enabled):
        if enabled != self.idleAnimations:
            self.settings["idleAnimations"] = enabled
            self.idleAnimationsChanged.emit()
            self._schedule_save()

    @Slot(str, result=float)
    def splitForMonitor(self, key):
        values = self.settings.setdefault("monitorSplits", {})
        value = values.get(key) if isinstance(values, dict) else None
        return float(value) if isinstance(value, (int, float)) and .30 <= value <= .9 else -1.0

    @Slot(str, float)
    def setSplitForMonitor(self, key, value):
        if key:
            self.settings.setdefault("monitorSplits", {})[key] = max(.30, min(.89, float(value)))
            self._schedule_save()

    @Slot(str)
    def clearSplitForMonitor(self, key):
        self.settings.setdefault("monitorSplits", {}).pop(key, None)
        self._schedule_save()

    @Property(int, notify=editorChanged)
    def pendingPaintDrafts(self):
        return len(self._texture_drafts)

    @Slot()
    def finishClose(self):
        self.endPixelStroke()
        self.endStyleEdit()
        self._close_draft_keys = list(self._texture_drafts)

    @Slot(result=str)
    def closeDraftName(self):
        if not self._close_draft_keys:
            return ""
        source, relative = self._close_draft_keys[0]
        return Path(relative).name

    @Slot(result=bool)
    def flushForClose(self):
        self.flush()
        return not self._settings_save_failed

    @Slot()
    def discardCloseDraft(self):
        if self._close_draft_keys:
            key = self._close_draft_keys.pop(0)
            self._texture_drafts.pop(key, None)
            self._texture_history.pop(key, None)
            self.editorChanged.emit()

    @Slot(result=str)
    def closeErrorText(self):
        return self._editor_error or self._status

    @Slot(result=bool)
    def savePendingCloseDraft(self):
        if not self._close_draft_keys:
            return True
        source, relative = self._close_draft_keys[0]
        picker = self.picker if source == self.source else PickerState(source, state_directory=self.state_directory)
        original = dict(picker.looks()).get(relative, {}).get("source", relative)
        source_path = source / original
        draft = self._texture_drafts.get((source, relative))
        if not source_path.is_file() or draft is None:
            self._editor_error = "Couldn’t find the skin for this paint draft."
            self.editorChanged.emit()
            return False
        number = 1
        while True:
            suffix = " painted" if number == 1 else f" painted {number}"
            path = source_path.with_stem(source_path.stem + suffix).with_suffix(".png")
            try:
                with path.open("xb") as stream:
                    draft.save(stream, format="PNG")
                break
            except FileExistsError:
                number += 1
            except OSError as error:
                try:
                    path.unlink(missing_ok=True)
                except OSError:
                    pass
                self._editor_error = f"Couldn't save painted skin - {error}"
                self.editorChanged.emit()
                return False
        relative_new = path.relative_to(source).as_posix()
        try:
            picker.copy_painted_skin(relative, relative_new, picker.style(relative) or clean_style({}))
        except OSError as error:
            path.unlink(missing_ok=True)
            self._editor_error = f"Couldn't save painted skin - {error}"
            self.editorChanged.emit()
            return False
        self._texture_drafts.pop((source, relative), None)
        self._texture_history.pop((source, relative), None)
        self._close_draft_keys.pop(0)
        self._editor_error = ""
        if source == self.source:
            self.all_skins.append(Skin(path, relative_new))
            self._metadata_saved()
        self.editorChanged.emit()
        return True

    def _schedule_game_sync(self):
        if self.gameSyncProfile:
            self._game_sync_timer.start(650)

    def _sync_game_roster(self):
        if not self.gameSyncProfile:
            return
        profile = Path(self.gameSyncProfile)
        try:
            if not profile.is_dir() or not self.source.is_dir():
                raise ValueError("The linked Minecraft profile or wardrobe folder is unavailable.")
            skins = self._approved_game_skins()
            outbox = profile / "config" / "daily-dress" / "sync-outbox"
            if self.prepare_game_sync(outbox, skins):
                self._status = f"Game roster ready · {len(skins)} approved"
                self.statusChanged.emit()
        except (OSError, ValueError) as error:
            self._status = f"Couldn’t update game roster · {error}"
            self.statusChanged.emit()
            self._game_sync_timer.start(5000)

    @Slot()
    def connectGameSync(self):
        profile = QFileDialog.getExistingDirectory(
            None, "Choose the Minecraft client profile for automatic sync", self.gameSyncProfile
        )
        if not profile:
            return
        if QMessageBox.question(None, "Connect game sync",
                "Keep this wardrobe’s approved looks in sync with this Minecraft profile automatically?"
                f"\n\n{profile}") != QMessageBox.Yes:
            return
        previous = self.settings.get("gameSync")
        self.settings["gameSync"] = {"source": str(self.source), "profile": str(Path(profile).resolve())}
        if self._save_settings():
            self._recover_legacy_game_snapshots()
            self.gameApprovalChanged.emit()
        elif previous is None:
            self.settings.pop("gameSync", None)
        else:
            self.settings["gameSync"] = previous

    def _start_preview(self):
        request, self._pending_preview = self._pending_preview, None
        if request is None or self._closed:
            return
        self._render_busy = True
        self._render_error = ""
        job = PreviewJob(self._renderer, request)
        job.signals.finished.connect(self._preview_finished)
        self._active_job = job
        self.renderStateChanged.emit()
        self._pool.start(job)

    @Slot(int, object, str)
    def _preview_finished(self, revision, frames, error):
        self._active_job = None
        self._render_busy = False
        if self._closed:
            return
        if revision == self._render_revision:
            self._render_error = "Preview unavailable — " + error if error else ""
            if frames is not None:
                if isinstance(frames, ViewportFrames):
                    self._set_viewport_packet(frames.packet)
                    self._game_preview_digest = frames.styled_digest
                    self._styled_atlas = frames.styled_atlas
                    frames = frames.fallback
                self._frames = frames
                self._stage_version += 1
                self.previewChanged.emit()
            self.gameApprovalChanged.emit()
            if (not self._editor_mode and self._status_filter == "gameApproved"
                    and self.current_skin() and not self._has_game_snapshot(self.current_skin())):
                self.apply_filters(changed_relative=self.current_skin().relative)
        if self._pending_preview:
            self._start_preview()
        else:
            self.renderStateChanged.emit()

    @Slot()
    def shutdown(self):
        self._closed = True
        self._pending_preview = None
        self._preview_timer.stop()
        self._materials_timer.stop()
        self._game_sync_timer.stop()
        self._pool.waitForDone()

    def _schedule_save(self):
        self._status = "Saving…"
        self.statusChanged.emit()
        self._save_timer.start()

    @Slot()
    def flush(self):
        self.endPixelStroke()
        self.endStyleEdit()
        if self._save_timer.isActive() or self._skin_style_dirty or self._settings_save_failed:
            self._save_timer.stop()
            self._save_settings()
        if self._game_sync_timer.isActive():
            self._game_sync_timer.stop()
            self._sync_game_roster()
            self._game_sync_timer.stop()

    def _save_settings(self):
        self.settings["source"] = str(self.source)
        self.settings.setdefault("references", {})[str(self.source)] = self.reference_relative
        try:
            if self._skin_style_dirty:
                self.picker.save()
                self._skin_style_dirty = False
            self.state_directory.mkdir(parents=True, exist_ok=True)
            temporary = self.settings_path.with_suffix(".tmp")
            temporary.write_text(json.dumps(self.settings, indent=2), encoding="utf-8")
            temporary.replace(self.settings_path)
            self._settings_save_failed = False
            self._status = "Saved ✓"
        except OSError:
            self._settings_save_failed = True
            self._status = "Couldn’t save — check folder access"
            self.statusChanged.emit()
            return False
        self.statusChanged.emit()
        self._schedule_game_sync()
        return True

    @Slot(int)
    def selectVisible(self, index):
        self._select_visible(index, keep_pixels=self._browsing_in_pixel_editor())

    def _browsing_in_pixel_editor(self):
        return self._editor_mode == "pixels" and not self.samplingColor

    @Slot(int)
    def navigatePixels(self, step):
        if self._editor_mode == "pixels" and not self.samplingColor and step in (-1, 1):
            self._select_visible(self.current_visible_index + step, keep_pixels=True)

    def _select_visible(self, index, *, keep_pixels=False):
        if not self._updating_model and 0 <= index < len(self.visible_indexes) and index != self.current_visible_index:
            self.endPixelStroke()
            if self._held_relative is not None:
                target = self.all_skins[self.visible_indexes[index]].relative
                self._held_relative = None
                self.apply_filters(preferred=target, keep_pixels=keep_pixels)
                return
            self.current_visible_index = index
            self._selection_for_editor(keep_pixels=keep_pixels)
            self.selectionChanged.emit()
            self._refresh_preview()

    @Slot(float)
    def rotate(self, degrees):
        self._yaw = (self._yaw + degrees) % 360
        self.previewYawChanged.emit()
        if not self._viewport_preview_active and not self._preview_timer.isActive():
            self._preview_timer.start()

    @Slot()
    def resetView(self):
        self._yaw = 25.0
        self.previewYawChanged.emit()
        if not self._viewport_preview_active:
            self._refresh_preview()

    @Slot(result="QVariantMap")
    def wardrobeLocation(self):
        return {
            "source": str(self.source), "search": self._search,
            "status": self._status_filter, "tag": self._tag_filter,
            "skin": self.selectedSkinKey, "index": self.current_visible_index,
            "held": self._held_relative or "",
        }

    @Slot("QVariantMap", result=bool)
    def restoreWardrobeLocation(self, location):
        if self._review_mode or location.get("source") != str(self.source):
            return False
        self._search = location["search"]
        self._status_filter = location["status"]
        self._tag_filter = location["tag"]
        self._held_relative = location["held"] or None
        self.apply_filters(preferred=location["skin"], fallback=location["index"])
        self.filtersChanged.emit()
        return True

    @Slot(str)
    def setSearch(self, text):
        if self._review_mode:
            return
        self._held_relative = None
        self._search = text
        self.apply_filters()

    @Slot(str)
    def setFilter(self, name):
        if self._review_mode:
            return
        self._held_relative = None
        status = {"Favorites": "favorite", "Game approved": "gameApproved", "Kept": "kept", "Maybe": "maybe",
                  "Unsorted": "unsorted", "Removed": "remove"}.get(name)
        categories = self.picker.categories()
        tag = name[4:] if name.startswith("tag:") and name[4:] in categories else next(
            (key for key, label in categories.items() if label == name), None)
        if name == "All":
            self._status_filter = self._tag_filter = ""
        elif status:
            self._status_filter = "" if self._status_filter == status else status
        elif tag:
            self._tag_filter = "" if self._tag_filter == tag else tag
        self.apply_filters()
        self.filtersChanged.emit()

    def _edit_metadata(self, **change):
        skin = self.current_skin()
        if not skin:
            return
        before = {**self.picker.get(skin.relative), "tags": self.picker.tags(skin.relative)}
        after = {**before, **change}
        if before == after:
            return
        try:
            self.picker.set(skin.relative, **after)
        except OSError:
            self._status = "Couldn’t save — check folder access"
            self.statusChanged.emit()
            return
        self.endStyleEdit()
        self._undo.append(("metadata", skin.relative, before, after))
        self._redo.clear()
        decided = self._review_mode and "status" in change and after["status"] != "unsorted"
        advance_after = self.visible_indexes[self.current_visible_index] if decided else None
        self._hold_if_filtered(skin, after)
        self.apply_filters(preferred=skin.relative, advance_after=advance_after, changed_relative=skin.relative)
        self.historyChanged.emit()
        self._metadata_saved()

    def _hold_if_filtered(self, skin, details):
        self._held_relative = skin.relative if not self._review_mode and not self._matches_browsing(skin, details) else None

    def _metadata_saved(self):
        self._schedule_game_sync()
        if not self._save_timer.isActive():
            self._status = "Saved ✓"
            self.statusChanged.emit()

    @Slot(str)
    def setStatus(self, status):
        if status in STATUSES:
            self._edit_metadata(status=status)

    @Slot()
    def toggleRemoved(self):
        skin = self.current_skin()
        if skin:
            status = self.picker.get(skin.relative)["status"]
            self.setStatus(self.picker.status_before_remove(skin.relative) if status == "remove" else "remove")

    @Slot(str)
    def setTag(self, tag):
        if tag in self.picker.categories():
            self._edit_metadata(tags=[tag])

    @Property("QStringList", notify=selectionChanged)
    def selectedTags(self):
        skin = self.current_skin()
        return self.picker.tags(skin.relative) if skin else []

    @Slot("QStringList")
    def setTags(self, tags):
        categories = self.picker.categories()
        self._edit_metadata(tags=[tag for tag in categories if tag in tags])

    @Property("QVariantList", notify=shadingBasesChanged)
    def shadingBases(self):
        if not hasattr(self, "picker"):
            return []
        return [{"key": skin.relative, "name": skin.name} for skin in self.all_skins
                if self.picker.is_shading_base(skin.relative)]

    @Slot()
    def toggleShadingBase(self):
        skin = self.current_skin()
        if skin is None:
            return
        try:
            self.picker.set_shading_base(skin.relative, not self.picker.is_shading_base(skin.relative))
        except OSError:
            self._status = "Couldn’t save shading base"
            self.statusChanged.emit()
            return
        self.shadingBasesChanged.emit()
        self.gameApprovalChanged.emit()
        if self._status_filter == "gameApproved":
            self.apply_filters(changed_relative=skin.relative)
        self._refresh_preview()
        self._metadata_saved()

    @Slot(str)
    def useShadingBase(self, key):
        if not key or self.picker.is_shading_base(key):
            self._change_style(shadingBase=key)

    @Property("QVariantList", notify=categoriesChanged)
    def categories(self):
        return [{"key": key, "name": name} for key, name in self.picker.categories().items()] if hasattr(self, "picker") else []

    @Slot(str, str, result=str)
    def saveCategory(self, key, name):
        name = " ".join(name.split())
        if not name:
            return "Enter a category name."
        categories = self.picker.categories()
        reserved = {"all", "game approved", "kept", "favorites", "maybe", "unsorted", "removed"}
        if name.casefold() in reserved or any(
                existing.casefold() == name.casefold() for k, existing in categories.items() if k != key):
            return "That name is already in use."
        if key and (key not in categories or key == "other"):
            return "Choose an editable category."
        try:
            self.picker.save_category(key or uuid4().hex, name)
        except OSError:
            return "Couldn’t save the category."
        self.categoriesChanged.emit()
        return ""

    @Slot()
    def duplicateLook(self):
        skin = self.current_skin()
        if not skin or self._editor_mode not in ("", "pixels") or self.samplingColor:
            return
        self.endPixelStroke()
        self.endStyleEdit()
        stem = skin.path.stem.replace("_", " ")
        names = {entry.name.casefold() for entry in self.all_skins}
        number = 2
        while f"Look {number} · {stem}".casefold() in names:
            number += 1
        name = f"Look {number} · {stem}"
        relative = f"@look:{uuid4().hex}"
        try:
            self.picker.duplicate_look(skin.relative, relative, skin.path.relative_to(self.source).as_posix(), name, self.options)
        except OSError:
            self._status = "Couldn’t duplicate look — check folder access"
            self.statusChanged.emit()
            return
        duplicate = Skin(skin.path, relative, name)
        self.all_skins.append(duplicate)
        self._hold_if_filtered(duplicate, self.picker.get(relative))
        self.apply_filters(preferred=relative, keep_pixels=self._editor_mode == "pixels")
        self._metadata_saved()

    @Slot(str)
    def setArmModel(self, model):
        skin = self.current_skin()
        before = self.selectedArmModel
        if not skin or model not in ("auto", "slim", "classic") or model == before:
            return
        self.endPixelStroke()
        self.endStyleEdit()
        if self._save_arm_model(skin.relative, model):
            self._undo.append(("armModel", skin.relative, before, model))
            self._redo.clear()
            self.historyChanged.emit()

    def _save_arm_model(self, relative, model):
        try:
            self.picker.set_model(relative, model)
        except OSError:
            self._status = "Couldn’t save arm model — check folder access"
            self.statusChanged.emit()
            self.armModelChanged.emit()
            return False
        for entry in self.visible_indexes:
            if self.all_skins[entry].relative == relative:
                self.model.refresh_entry(entry, ("thumbnail",))
                break
        skin = self.current_skin()
        if skin and skin.relative == relative:
            if self._editor_mode == "pixels":
                self._viewport_edit_session += 1
            self.armModelChanged.emit()
            self._refresh_preview()
        self._metadata_saved()
        return True

    def _history(self, undo, confirmed_action=None):
        self.endPixelStroke()
        if self._favorite_eye_original is not None:
            self.endStyleEdit()
            undo_stack, redo_stack = self._favorite_eye_undo, self._favorite_eye_redo
            stack, other = (undo_stack, redo_stack) if undo else (redo_stack, undo_stack)
            if stack:
                other.append(self._style_snapshot())
                self._restore_eye_session_options(stack.pop())
                self._redraw_eyes()
                self._refresh_preview()
                self.historyChanged.emit()
            return
        if self.texturePainting:
            key = (self.source, self._editor_relative)
            undo_stack, redo_stack = self._texture_history.get(key, ([], []))
            stack, other = (undo_stack, redo_stack) if undo else (redo_stack, undo_stack)
            if stack:
                other.append(self._texture_drafts.get(key))
                restored = stack.pop()
                if restored is None:
                    self._texture_drafts.pop(key, None)
                else:
                    self._texture_drafts[key] = restored
                self._redraw_pixels()
                self._refresh_preview()
                self.historyChanged.emit()
            return
        self.endStyleEdit()
        stack, other = (self._undo, self._redo) if undo else (self._redo, self._undo)
        if not stack:
            return
        action = stack[-1]
        kind, relative, before, after = action
        if undo and confirmed_action is not None and action is not confirmed_action:
            return
        if undo and relative != self.selectedSkinKey and action is not confirmed_action:
            self._pending_cross_skin_undo = action
            skin = next((entry for entry in self.all_skins if entry.relative == relative), None)
            description = {
                "style": "a style change", "reference": "a wardrobe reference change",
                "pixels": "a recolor area edit", "approval": "a recolor approval",
                "armModel": "an arm model change", "metadata": "a wardrobe decision",
            }.get(kind, "an edit")
            self.undoBoundaryRequested.emit(skin.name if skin else "", description)
            return
        if kind == "style":
            self._restore_style(relative, before if undo else after)
        elif kind == "reference":
            self._set_style_reference(before if undo else after)
        elif kind == "pixels":
            restored = before if undo else after
            if not self._save_corrections(relative, restored):
                return
            skin = self.current_skin()
            if self._editor_mode == "pixels" and skin and self._editor_relative == skin.relative == relative:
                # The preview reads the open editor's copy when it queues a frame.
                self._editor_corrections = dict(restored)
                self._redraw_pixels()
        elif kind == "approval":
            identity, pixels = before if undo else after
            if not self._save_approvals(relative, identity, pixels):
                return
        elif kind == "armModel":
            if not self._save_arm_model(relative, before if undo else after):
                return
        else:
            try:
                self.picker.set(relative, **(before if undo else after))
            except OSError:
                self._status = "Couldn’t save — check folder access"
                self.statusChanged.emit()
                return
        stack.pop()
        other.append(action)
        if kind in ("armModel", "approval"):
            self.historyChanged.emit()
            return
        preferred = relative if relative and not self._editor_mode else None
        advance_after = None
        if kind == "metadata" and not self._editor_mode:
            skin = next((skin for skin in self.all_skins if skin.relative == relative), None)
            if skin is not None:
                self._hold_if_filtered(skin, before if undo else after)
            if self._review_mode and not undo and self.current_skin() == skin and after["status"] != "unsorted":
                advance_after = self.visible_indexes[self.current_visible_index]
        self.apply_filters(preferred=preferred, advance_after=advance_after,
                           changed_relative=relative if kind == "metadata" else None)
        self.historyChanged.emit()
        if kind == "metadata":
            self._metadata_saved()
        else:
            self._schedule_save()

    @Slot()
    def undo(self):
        self._history(True)

    @Slot()
    def confirmCrossSkinUndo(self):
        action = self._pending_cross_skin_undo
        self._pending_cross_skin_undo = None
        if action is not None:
            self._history(True, confirmed_action=action)

    @Slot()
    def cancelCrossSkinUndo(self):
        self._pending_cross_skin_undo = None

    @Slot()
    def redo(self):
        self._history(False)

    @Property(str, notify=editorChanged)
    def editorMode(self):
        return self._editor_mode

    @Property(str, notify=editorChanged)
    def editorSource(self):
        return f"image://skins/editor/{self._editor_version}" if not self._editor_image.isNull() else ""

    @Property(str, notify=editorChanged)
    def editorError(self):
        return self._editor_error

    @Property(int, notify=editorChanged)
    def correctionCount(self):
        return len(self._editor_corrections)

    @Property("QVariantList", notify=armModelChanged)
    def atlasGuides(self):
        if self._editor_texture is None:
            return []
        slim = resolve_skin_model(self._editor_texture, self.selectedArmModel) == "slim"
        return [
            {"label": name, "outer": outer, "x": x, "y": y,
             "width": 2 * (width + depth), "height": depth + height,
             "capInset": depth, "capWidth": 2 * width, "capHeight": depth}
            for name, base, overlay, width, depth, height in player_uv_parts(slim)
            for outer, (x, y) in ((False, base), (True, overlay))
        ]

    def _selection_for_editor(self, *, keep_pixels=False):
        skin = self.current_skin()
        relative = skin.relative if skin else None
        if self._editor_mode and self._editor_relative != relative:
            if keep_pixels and skin:
                self._load_pixel_skin(skin)
            else:
                self.closeEditor()
        if self._style_relative != relative:
            self.endStyleEdit()
            self._style_relative = relative
            saved = self.picker.style(relative)
            default_matching = {"hairEnabled": True, "skinEnabled": True} if skin and self.reference_skin() else {}
            self.options = clean_style({**default_matching, **(saved if isinstance(saved, dict) else {})})
            self._sync_hsl()
            self.styleChanged.emit()
        self._material_counts = {}
        self.materialsChanged.emit()
        if self._inspect_materials:
            self._materials_timer.start()

    @Property("QVariantMap", notify=materialsChanged)
    def materialCounts(self):
        return dict(self._material_counts)

    @Slot(bool)
    def setMaterialInspection(self, enabled):
        self._inspect_materials = enabled
        if enabled:
            self._materials_timer.start()
        else:
            self._materials_timer.stop()

    def _refresh_material_counts(self):
        skin = self.current_skin()
        try:
            if skin:
                _texture, detected = self._get_materials(skin)
                corrected = apply_category_overrides(detected, self._active_corrections(skin))
                self._material_counts = {material: len(getattr(corrected, material))
                                         for material in ("hair", "skin", "eyes", "outfit", "accessory")}
        except (ValueError, OSError):
            self._material_counts = {}
        self.materialsChanged.emit()

    def _get_materials(self, skin):
        key = (skin.path, skin.path.stat().st_mtime_ns)
        if self._material_cache is None or self._material_cache[0] != key:
            with Image.open(skin.path) as source:
                texture, _ = normalize_skin(source)
            auto = classify_skin_categories(texture, recommended_hair_tolerance(texture))
            self._material_cache = key, texture, auto
        return self._material_cache[1:]

    @Slot()
    def openPixels(self):
        skin = self.current_skin()
        if not skin:
            return
        self.closeEditor()
        self._editor_mode = "pixels"
        self._mirror_pixels = False
        self._editor_filter = "all"
        self._load_pixel_skin(skin)
        if self.viewportAvailable:
            self._refresh_preview()

    def _load_pixel_skin(self, skin):
        self._viewport_edit_session += 1
        self._editor_relative = skin.relative
        self._editor_error = ""
        self._editor_texture = self._editor_auto = None
        self._editor_image = QImage()
        self._editor_corrections = {}
        try:
            self._editor_texture, self._editor_auto = self._get_materials(skin)
            counts = Counter()
            for count, (r, g, b, alpha) in self._editor_texture.getcolors(4096):
                if alpha >= 48:
                    counts[(r, g, b)] += count
            self._texture_skin_colors = ["#%02X%02X%02X" % rgb for rgb, _ in counts.most_common(8)]
            self._editor_corrections = self.picker.get_corrections(skin.relative)
            self._redraw_pixels()
        except (OSError, ValueError) as error:
            self._editor_error = "Couldn’t open texture — " + str(error)
            self.editorChanged.emit()
        self.armModelChanged.emit()
        self.historyChanged.emit()

    @Property(bool, notify=editorChanged)
    def texturePainting(self):
        return self._texture_painting and self._editor_mode == "pixels" and self._editor_texture is not None

    @Property(bool, notify=editorChanged)
    def hasTextureDraft(self):
        return (self.source, self._editor_relative) in self._texture_drafts

    @Property(str, notify=editorChanged)
    def textureColor(self):
        return self._texture_color

    @Property("QStringList", notify=editorChanged)
    def textureSkinColors(self):
        return self._texture_skin_colors if self._editor_texture is not None else []

    @Property("QStringList", notify=editorChanged)
    def textureRecentColors(self):
        return self._texture_recent_colors

    @Slot(str)
    def setTextureColor(self, value):
        color = QColor(value)
        if not self.texturePainting or not color.isValid():
            return
        self.endPixelStroke()
        value = color.name().upper()
        self._texture_color = value
        self._texture_recent_colors = [
            value, *(entry for entry in self._texture_recent_colors if entry != value)
        ][:8]
        self.editorChanged.emit()

    @Slot(int, int, str, result=bool)
    def sampleStyleColor(self, x, y, key):
        if (self._editor_mode != "pixels" or self.texturePainting or self._editor_texture is None
                or key not in ("hairColor", "skinColor", "outfitColor", "accessoryColor")
                or not (0 <= x < 64 and 0 <= y < 64)):
            return False
        r, g, b, alpha = self._editor_texture.getpixel((x, y))
        if alpha < 48:
            return False
        self.setColor(key, f"#{r:02X}{g:02X}{b:02X}")
        return True

    @Slot(int, int, bool, result=bool)
    def sampleTextureColor(self, x, y, original):
        if not self.texturePainting or not (0 <= x < 64 and 0 <= y < 64):
            return False
        texture = self._editor_texture if original else self._texture_drafts.get(
            (self.source, self._editor_relative), self._editor_texture
        )
        r, g, b, alpha = texture.getpixel((x, y))
        if alpha < 48:
            return False
        self.setTextureColor("#%02X%02X%02X" % (r, g, b))
        return True

    @Slot(bool)
    def setTexturePainting(self, enabled):
        self.endPixelStroke()
        self._viewport_edit_session += 1
        self._texture_painting = enabled and self._editor_texture is not None and not self.samplingColor
        self._editor_error = ""
        self._redraw_pixels()
        self._refresh_preview()
        self.historyChanged.emit()

    @Slot()
    def chooseTextureColor(self):
        color = QColorDialog.getColor(QColor(self._texture_color), None, "Choose paint color")
        if color.isValid():
            self.setTextureColor(color.name())

    @Property(int, notify=editorChanged)
    def copiedTexturePartCount(self):
        return len(self._copied_texture_parts[2]) if self._copied_texture_parts else 0

    @Slot("QStringList", result=str)
    def copyTextureParts(self, names):
        if not self.texturePainting or self._editor_texture is None or not names:
            return ""
        self.endPixelStroke()
        key = (self.source, self._editor_relative)
        donor = self._texture_drafts.get(key, self._editor_texture)
        donor_slim = resolve_skin_model(self._editor_texture, self.selectedArmModel) == "slim"
        self._copied_texture_parts = (donor.copy(), donor_slim, tuple(names))
        self.editorChanged.emit()
        return "Ready to paste in Paint Skin."

    @Slot(result=str)
    def pasteTextureParts(self):
        if not self.texturePainting or self._editor_texture is None or not self._copied_texture_parts:
            return ""
        donor, donor_slim, names = self._copied_texture_parts
        target_slim = resolve_skin_model(self._editor_texture, self.selectedArmModel) == "slim"
        if donor_slim != target_slim and any(name.endswith(" arm") for name in names):
            return "The skins use different arm widths. Match their arm models or copy without arms."

        self.endPixelStroke()
        key = (self.source, self._editor_relative)
        previous = self._texture_drafts.get(key)
        current = previous if previous is not None else self._editor_texture
        draft = current.copy()
        for name, base, outer, width, depth, height in player_uv_parts(target_slim):
            if name in names:
                for origin in (base, outer):
                    for box in cuboid_face_boxes(origin, width, depth, height).values():
                        draft.paste(donor.crop(box), box)
        if draft.tobytes() != current.tobytes():
            self._texture_drafts[key] = draft
            self._record_texture_edit(key, previous)
            self._redraw_pixels()
            self._refresh_preview()
        return ""

    @Slot()
    def revertTextureDraft(self):
        self.endPixelStroke()
        key = (self.source, self._editor_relative)
        before = self._texture_drafts.pop(key, None)
        if before is not None:
            self._record_texture_edit(key, before)
        self._redraw_pixels()
        self._refresh_preview()

    @staticmethod
    def _painted_path(original, name):
        name = name.strip().removesuffix(".png").rstrip()
        if (not name or len(name) > 160 or not name.isprintable()
                or any(char in '<>:"/\\|?*' for char in name) or name.endswith(".")
                or name.split(".", 1)[0].upper() in {
                    "CON", "PRN", "AUX", "NUL", *(f"{prefix}{n}" for prefix in ("COM", "LPT") for n in range(1, 10))
                }):
            raise ValueError("Enter a valid skin filename without folder separators or special characters.")
        return original.with_name(name + ".png")

    @Slot(result=str)
    def paintedNameSuggestion(self):
        return self._new_skin_name("painted")

    @Slot(result=str)
    def styledNameSuggestion(self):
        return self._new_skin_name("styled")

    def _new_skin_name(self, suffix):
        skin = self.current_skin()
        if not skin:
            return ""
        stem = skin.name[:145].strip()
        try:
            self._painted_path(skin.path, f"{stem} {suffix}")
        except ValueError:
            stem = skin.path.stem[:145].strip()
        number = 1
        while True:
            name = f"{stem} {suffix}" + ("" if number == 1 else f" {number}")
            if not skin.path.with_name(name + ".png").exists():
                return name
            number += 1

    @Slot(str, result=str)
    def saveStyledAs(self, name):
        skin = self.current_skin()
        if not skin or not self._can_approve_in_current_view() or self.previewBusy or self.previewError:
            return "Wait for the Styled preview to finish."
        try:
            path = self._painted_path(skin.path, name)
            texture, model, digest = self._game_look(skin)
            if digest != self._game_preview_digest:
                self._refresh_preview()
                return "The Styled preview changed. Try again once it finishes."
            stream = path.open("xb")
        except FileExistsError:
            return "A skin with that filename already exists."
        except (ValueError, OSError) as error:
            return str(error)
        relative = path.relative_to(self.source).as_posix()
        try:
            with stream:
                texture.save(stream, format="PNG")
            self.picker.add_styled_skin(relative, skin.relative, model, clean_style({}), path.stem)
        except OSError as error:
            path.unlink(missing_ok=True)
            return f"Couldn’t save styled skin — {error}"
        saved = Skin(path, relative, path.stem)
        self.all_skins.append(saved)
        self._hold_if_filtered(saved, self.picker.get(relative))
        self.apply_filters(preferred=relative)
        self._metadata_saved()
        return ""

    @Slot(result=bool)
    def paintSaveNeedsConfirmation(self):
        skin = self.current_skin()
        return bool(skin and not self.picker.is_painted_copy(skin.relative))

    @Property(bool, notify=editorChanged)
    def canSavePaintInPlace(self):
        return self.texturePainting and not self._editor_relative.startswith("@look:")

    @Slot(bool, result=str)
    def saveTextureInPlace(self, confirmed):
        self.endPixelStroke()
        skin = self.current_skin()
        if not self.canSavePaintInPlace or not skin or skin.relative != self._editor_relative:
            return "Use Save as new skin for this look."
        if self.paintSaveNeedsConfirmation() and not confirmed:
            return "Confirm before replacing the original PNG."
        key = (self.source, skin.relative)
        draft = self._texture_drafts.get(key)
        if draft is None:
            return "There are no painted changes to save."
        temporary = None
        try:
            with Image.open(skin.path) as image:
                original, _ = normalize_skin(image)
                if image.size != (64, 64):
                    return "Use Save as new skin to preserve the resolution of the original PNG."
            if original.tobytes() != self._editor_texture.tobytes():
                return "The PNG changed on disk. Use Save as new skin to keep both versions."
            with NamedTemporaryFile(dir=skin.path.parent, suffix=".tmp", delete=False) as stream:
                temporary = Path(stream.name)
                draft.save(stream, format="PNG")
            temporary.replace(skin.path)
        except (OSError, ValueError) as error:
            return f"Couldn’t save painted skin — {error}"
        finally:
            if temporary:
                try:
                    temporary.unlink(missing_ok=True)
                except OSError:
                    pass
        self._texture_drafts.pop(key, None)
        self._texture_history.pop(key, None)
        self._material_cache = self._eye_cache = None
        self.source_revision += 1
        for index, entry in enumerate(self.all_skins):
            if entry.path == skin.path:
                self.model.refresh_entry(index, ("thumbnail",))
        self._read_reference()
        self.styleChanged.emit()
        self._load_pixel_skin(skin)
        self._refresh_preview()
        self.selectionChanged.emit()
        self._metadata_saved()
        return ""

    @Slot(result=str)
    @Slot(str, result=str)
    def saveTextureAs(self, name=None):
        self.endPixelStroke()
        skin = self.current_skin()
        if not self.texturePainting or not skin or skin.relative != self._editor_relative:
            return "Open a Paint Skin draft first."
        draft = self._texture_drafts.get((self.source, skin.relative))
        if draft is None:
            return "There are no painted changes to save."
        try:
            path = self._painted_path(skin.path, self.paintedNameSuggestion() if name is None else name)
            stream = path.open("xb")
        except FileExistsError:
            return "A skin with that filename already exists."
        except (ValueError, OSError) as error:
            return str(error)
        relative = path.relative_to(self.source).as_posix()
        try:
            with stream:
                draft.save(stream, format="PNG")
            self.picker.copy_painted_skin(skin.relative, relative, self.options, path.stem)
        except OSError as error:
            path.unlink(missing_ok=True)
            return f"Couldn’t save painted skin — {error}"
        self._texture_drafts.pop((self.source, skin.relative), None)
        self._texture_history.pop((self.source, skin.relative), None)
        saved_skin = Skin(path, relative, path.stem)
        self.all_skins.append(saved_skin)
        self._texture_painting = False
        self._hold_if_filtered(saved_skin, self.picker.get(relative))
        self.apply_filters(preferred=relative, keep_pixels=True)
        self._metadata_saved()
        self.historyChanged.emit()
        return ""

    @Slot()
    def closeEditor(self):
        self.endPixelStroke()
        self.endStyleEdit()
        was_editing_favorite = self._favorite_eye_original is not None
        if was_editing_favorite:
            self._restore_eye_session_options(self._favorite_eye_original)
            self._favorite_eye_original = None
            self._favorite_eye_name = ""
            self._favorite_eye_undo.clear()
            self._favorite_eye_redo.clear()
        if self._editor_mode:
            was_painting = self.texturePainting
            self._texture_painting = False
            self._viewport_edit_session += 1
            self._editor_mode = self._editor_error = ""
            self._editor_relative = self._editor_texture = self._editor_auto = None
            self._editor_corrections = {}
            self._sampling_color = ""
            self._editor_image = QImage()
            self.editorChanged.emit()
            self.historyChanged.emit()
            if was_painting or was_editing_favorite:
                self._refresh_preview()
            self.gameApprovalChanged.emit()

    @Slot(str)
    def setMaskFilter(self, material):
        if self._editor_mode == "pixels":
            self._editor_filter = material
            self._redraw_pixels()

    def _set_editor_image(self, image):
        self._editor_image = pil_to_qimage(image)
        self._editor_version += 1
        self.editorChanged.emit()

    def _redraw_pixels(self):
        if self._editor_texture is None:
            return
        if self.texturePainting:
            draft = self._texture_drafts.get((self.source, self._editor_relative), self._editor_texture)
            self._set_editor_image(draft.resize((256, 256), Image.Resampling.NEAREST))
            return
        show_auto = self._editor_filter == "auto"
        corrected = self._editor_auto if show_auto else apply_category_overrides(self._editor_auto, self._editor_corrections)
        image = self._editor_texture.resize((256, 256), Image.Resampling.NEAREST)
        draw = ImageDraw.Draw(image)
        for material, color in CATEGORY_COLORS.items():
            if self._editor_filter not in ("all", "auto", material):
                continue
            mask = getattr(corrected, "ignored" if material == "ignore" else material)
            # Trace the outside of each connected area, leaving its pixels readable.
            for x, y in mask:
                left, top = x * 4, y * 4
                right, bottom = left + 3, top + 3
                if (x - 1, y) not in mask:
                    draw.line((left, top, left, bottom), fill=color)
                if (x + 1, y) not in mask:
                    draw.line((right, top, right, bottom), fill=color)
                if (x, y - 1) not in mask:
                    draw.line((left, top, right, top), fill=color)
                if (x, y + 1) not in mask:
                    draw.line((left, bottom, right, bottom), fill=color)
        for (x, y), material in self._editor_corrections.items():
            if self._editor_filter in ("all", material):
                # A white corner mark distinguishes manual edits from the tint.
                draw.line((x * 4, y * 4, x * 4 + 2, y * 4), fill="white")
                draw.point((x * 4, y * 4 + 1), fill="white")
        self._set_editor_image(image)

    @Property(bool, notify=editorChanged)
    def samplingColor(self):
        return bool(self._sampling_color)

    @Property(str, notify=editorChanged)
    def samplingTarget(self):
        return {
            "hairColor": "hair color",
            "skinColor": "skin tone",
            "outfitColor": "outfit color",
            "accessoryColor": "accessory color",
        }.get(self._sampling_color, "")

    @Slot(str)
    def openColorSampler(self, name):
        if name in ("hairColor", "skinColor", "outfitColor", "accessoryColor"):
            self.openPixels()
            if self._editor_texture is not None:
                self._sampling_color = name
                self.setMaskFilter("none")

    @Slot(int, int, str, bool)
    @Slot(int, int, str, bool, str, str)
    def paintPixel(self, x, y, material, restore, mode="recolor", layer=""):
        if self._editor_mode != "pixels" or self._editor_texture is None or not (0 <= x < 64 and 0 <= y < 64):
            self._stroke_last = None
            return
        if material not in CATEGORY_COLORS:
            return
        if self._sampling_color:
            color = self._editor_texture.getpixel((x, y))
            if not restore and color[3] >= 48:
                self.setColor(self._sampling_color, "#%02X%02X%02X" % color[:3])
                self.closeEditor()
            return
        points = self._stroke_points(x, y)
        if self.texturePainting and layer:
            slim = resolve_skin_model(self._editor_texture, self.selectedArmModel) == "slim"
            boxes = [
                box for _, base, outer, width, depth, height in player_uv_parts(slim)
                for box in cuboid_face_boxes(outer if layer == "outer" else base, width, depth, height).values()
            ]
            points = [(px, py) for px, py in points
                      if any(left <= px < right and top <= py < bottom for left, top, right, bottom in boxes)]
        self._paint_pixels(points, material, restore, mode)

    @Slot(int, int, str, result=int)
    def matchPixelColor(self, x, y, material):
        """Assign the picked source RGB across both layers as one undoable edit."""
        texture = self._editor_texture
        if (self._editor_mode != "pixels" or texture is None or self.samplingColor
                or material not in CATEGORY_COLORS or not (0 <= x < 64 and 0 <= y < 64)):
            return -1
        pixels = texture.load()
        color = pixels[x, y]
        if color[3] < 48:
            return -1

        return self._assign_skin_pixels(material, color[:3], (x, y))

    @Slot(str, result=int)
    def setAllPixels(self, material):
        if (self._editor_mode != "pixels" or self._editor_texture is None
                or self.samplingColor or material not in CATEGORY_COLORS):
            return -1
        return self._assign_skin_pixels(material)

    def _assign_skin_pixels(self, material, rgb=None, picked=None):
        texture = self._editor_texture
        pixels = texture.load()
        slim = resolve_skin_model(texture, self.selectedArmModel) == "slim"
        matches = set()
        for _name, base, overlay, width, depth, height in player_uv_parts(slim):
            for origin in (base, overlay):
                for left, top, right, bottom in cuboid_face_boxes(origin, width, depth, height).values():
                    matches.update((px, py) for py in range(top, bottom) for px in range(left, right)
                                   if pixels[px, py][3] >= 48
                                   and (rgb is None or pixels[px, py][:3] == rgb))
        if picked is not None and picked not in matches:
            return -1

        self.endPixelStroke()
        before = dict(self._editor_corrections)
        self._editor_corrections.update(dict.fromkeys(matches, material))
        if self._editor_corrections != before:
            self._redraw_pixels()
            if not self._commit_pixels(before):
                return -1
        return len(matches)

    @Slot(bool)
    def setMirrorPixels(self, enabled):
        self.endPixelStroke()
        self._mirror_pixels = enabled

    @Slot(int, int, str, str)
    @Slot(int, int, str, str, bool)
    def fillTextureRegion(self, x, y, layer, mode, wrap=False):
        if not self.texturePainting or self._editor_texture is None or layer not in ("base", "outer"):
            return
        if mode not in ("recolor", "add", "erase"):
            return
        slim = resolve_skin_model(self._editor_texture, self.selectedArmModel) == "slim"
        for _, base, outer, width, depth, height in player_uv_parts(slim):
            boxes = cuboid_face_boxes(outer if layer == "outer" else base, width, depth, height)
            face = next((name for name, (left, top, right, bottom) in boxes.items()
                         if left <= x < right and top <= y < bottom), None)
            if face is not None:
                break
        else:
            return
        seams = cuboid_fill_seams(boxes, width, depth, height) if wrap else {}
        faces = {
            (px, py): name
            for name, (left, top, right, bottom) in boxes.items() if wrap or name == face
            for px in range(left, right) for py in range(top, bottom)
        }

        self.endPixelStroke()
        key = (self.source, self._editor_relative)
        texture = self._texture_drafts.get(key, self._editor_texture)
        seed = texture.getpixel((x, y))
        if (mode != "add" and seed[3] == 0) or (mode == "recolor" and seed[3] < 48):
            return
        pending = [(x, y)]
        visited = set()
        region = []
        while pending:
            px, py = pending.pop()
            if (px, py) in visited:
                continue
            visited.add((px, py))
            color = texture.getpixel((px, py))
            if color != seed and (seed[3] != 0 or color[3] != 0):
                continue
            region.append((px, py))
            face_name = faces[(px, py)]
            pending.extend(point for point in ((px - 1, py), (px + 1, py), (px, py - 1), (px, py + 1))
                           if faces.get(point) == face_name)
            pending.extend(seams.get((px, py), ()))
        self._paint_pixels(region, "hair", False, mode)
        self.endPixelStroke()

    def _paint_pixels(self, points, material, restore, mode="recolor"):
        if not points:
            return
        if self._mirror_pixels:
            slim = resolve_skin_model(self._editor_texture, self.selectedArmModel) == "slim"
            mirror = mirrored_skin_pixels(slim)
            points = [*points, *(mirror[point] for point in points if point in mirror)]
        if self.texturePainting:
            key = (self.source, self._editor_relative)
            previous = self._texture_drafts.get(key)
            draft = (previous if previous is not None else self._editor_texture).copy()
            paint = QColor(self._texture_color).getRgb()
            changed = False
            for point in points:
                original = self._editor_texture.getpixel(point)
                alpha = draft.getpixel(point)[3]
                if restore:
                    color = original
                elif mode == "erase":
                    color = (0, 0, 0, 0)
                elif mode == "add":
                    color = (*paint[:3], 255)
                elif alpha >= 48:
                    color = (*paint[:3], alpha)
                else:
                    continue
                if draft.getpixel(point) != color:
                    draft.putpixel(point, color)
                    changed = True
            if changed:
                if self._texture_stroke is None:
                    self._texture_stroke = (key, previous)
                self._texture_drafts[key] = draft
                self._redraw_pixels()
                if not self._preview_timer.isActive():
                    self._preview_timer.start()
            return
        if self._stroke_before is None:
            self._stroke_before = dict(self._editor_corrections)
        changed = False
        for px, py in points:
            coordinate = (px, py)
            if restore:
                changed |= self._editor_corrections.pop(coordinate, None) is not None
            elif self._editor_texture.getpixel(coordinate)[3] >= 48 and self._editor_corrections.get(coordinate) != material:
                self._editor_corrections[coordinate] = material
                changed = True
        if changed:
            self._redraw_pixels()
            if not self._preview_timer.isActive():
                self._preview_timer.start()

    def _stroke_points(self, x, y):
        ox, oy = self._stroke_last or (x, y)
        self._stroke_last = (x, y)
        steps = max(abs(x - ox), abs(y - oy), 1)
        return [(round(ox + (x - ox) * i / steps), round(oy + (y - oy) * i / steps))
                for i in range(1, steps + 1)]

    def _active_corrections(self, skin):
        if self._editor_mode == "pixels" and self._editor_relative == skin.relative:
            return dict(self._editor_corrections)
        return self.picker.get_corrections(skin.relative)

    def _approval_context(self):
        skin = self.current_skin()
        if self._editor_mode != "pixels" or not skin or skin.relative != self._editor_relative:
            raise ValueError("Open Edit Color Areas first")
        raw = skin.path.read_bytes()
        with Image.open(skin.path) as source:
            current, _ = normalize_skin(source)
        if current.tobytes() != self._editor_texture.tobytes():
            raise ValueError("The source skin changed; reopen the editor")
        detector = Path(__file__).with_name("skin_styler_core.py")
        identity = {"source": str(skin.path.resolve()), "source_sha256": hashlib.sha256(raw).hexdigest(),
                    "detector_sha256": hashlib.sha256(detector.read_bytes()).hexdigest(),
                    "model": resolve_skin_model(current, self.selectedArmModel), "schema": 1}
        classification = apply_category_overrides(self._editor_auto, self._editor_corrections)
        labels = {f"{x},{y}": category for category in ("hair", "skin", "eyes", "outfit", "accessory", "ignore")
                  for x, y in getattr(classification, {"ignore": "ignored"}.get(category, category))}
        return skin, identity, labels

    @Slot(str, "QVariantList", str, bool, result=int)
    def reviewViewportCells(self, token, cells, material, approve):
        if not self.acceptsViewportEdits(token) or material not in ("hair", "skin", "eyes", "outfit", "accessory", "ignore"):
            return -1
        try:
            self.endPixelStroke()
            skin, identity, labels = self._approval_context()
            before = self.picker.approvals(skin.relative, identity)
            saved = {k: v for k, v in before.items() if isinstance(v, dict) and labels.get(k) == v.get("label")}
            targets = {f"{int(cell) % 64},{int(cell) // 64}" for cell in cells
                       if type(cell) in (int, float) and 0 <= cell < 4096 and cell == int(cell)}
            targets = {key for key in targets if labels.get(key) == material}
            stamp = datetime.now(timezone.utc).isoformat()
            for key in targets:
                if approve:
                    saved.setdefault(key, {"label": material, "approved_at": stamp})
                else:
                    saved.pop(key, None)
            if saved != before:
                if not self._save_approvals(skin.relative, identity, saved):
                    return -1
                self._undo.append(("approval", skin.relative, (identity, before), (identity, saved)))
                self._redo.clear()
                self.historyChanged.emit()
            return len(targets)
        except (OSError, ValueError) as error:
            self._status = "Couldn’t save approval — " + str(error)
            self.statusChanged.emit()
            return -1
    def _save_approvals(self, relative, identity, pixels):
        try:
            self.picker.set_approvals(relative, identity, pixels)
        except OSError as error:
            self._status = "Couldn’t save approval — " + str(error)
            self.statusChanged.emit()
            return False
        self._status = "Saved ✓"
        self.statusChanged.emit()
        return True

    def _save_corrections(self, relative, corrections):
        previous = self.picker.source_data.get(relative)
        try:
            self.picker.set_corrections(relative, corrections)
        except OSError:
            if previous is None:
                self.picker.source_data.pop(relative, None)
            else:
                self.picker.source_data[relative] = previous
            self._status = "Couldn’t save pixel corrections — check folder access"
            self.statusChanged.emit()
            return False
        self._status = "Saved ✓"
        self.statusChanged.emit()
        if self._inspect_materials:
            self._materials_timer.start()
        self._schedule_game_sync()
        return True

    def _commit_pixels(self, before):
        after = dict(self._editor_corrections)
        if before == after:
            return True
        skin = self.current_skin()
        if not skin or skin.relative != self._editor_relative:
            return False
        saved = self._save_corrections(skin.relative, after)
        if saved:
            self._undo.append(("pixels", skin.relative, before, after))
            self._redo.clear()
            self.historyChanged.emit()
        else:
            self._editor_corrections = before
            self._redraw_pixels()
        self._refresh_preview()
        return saved

    def _record_texture_edit(self, key, before):
        undo, redo = self._texture_history.setdefault(key, ([], []))
        undo.append(before)
        del undo[:-100]
        redo.clear()
        self.historyChanged.emit()

    @Slot()
    def endPixelStroke(self):
        self._stroke_last = None
        if self._texture_stroke is not None:
            key, before = self._texture_stroke
            self._texture_stroke = None
            self._record_texture_edit(key, before)
        if self._stroke_before is not None:
            before, self._stroke_before = self._stroke_before, None
            self._commit_pixels(before)

    @Slot(int, int, int, int)
    def resetPixels(self, x1, y1, x2, y2):
        if self._editor_mode != "pixels":
            return
        self.endPixelStroke()
        before = dict(self._editor_corrections)
        self._editor_corrections = {
            (x, y): material for (x, y), material in before.items()
            if not (min(x1, x2) <= x <= max(x1, x2) and min(y1, y2) <= y <= max(y1, y2))
        }
        if before != self._editor_corrections:
            self._redraw_pixels()
            self._commit_pixels(before)

    def _eye_source_path(self, options=None):
        options = self.options if options is None else options
        if options["eyeBase"]:
            return None
        source = options["eyeReference"]
        if source == "@legacy":
            path = Path(__file__).with_name("custom-eye-reference.png")
            return path if path.is_file() else None
        if not source:
            skin = self.reference_skin() or self.current_skin()
        else:
            skin = next((skin for skin in self.all_skins if skin.relative == source), None)
        return skin.path if skin else None

    @Property(bool, notify=styleChanged)
    def hasEyeReference(self):
        return bool(self.options["eyeBase"]) or self.options["eyeReference"] == "@preset" or self._eye_source_path() is not None

    @Property(bool, constant=True)
    def hasLegacyEyes(self):
        return Path(__file__).with_name("custom-eye-reference.png").is_file()

    @Property(str, notify=styleChanged)
    def eyeReferenceName(self):
        source = self.options["eyeReference"]
        if self.options["eyeBase"]:
            return source.removeprefix("@saved:")
        if source == "@preset":
            return "Soft lashes preset"
        if source == "@legacy":
            return "Legacy saved eyes"
        path = self._eye_source_path()
        if path:
            return path.stem.replace("_", " ") if source else (
                "Follows style reference" if self.reference_skin() else "This skin’s eyes")
        return "Eye source unavailable" if source else "No eye reference yet"

    def _base_eyes(self):
        path = self._eye_source_path()
        try:
            key = (path, path.stat().st_mtime_ns if path else self.options["eyeReference"], self.options["eyeBase"])
            if self._eye_cache is None or self._eye_cache[0] != key:
                if path:
                    with Image.open(path) as source:
                        base = eye_template(source, self.options)
                else:
                    base = eye_template(None, self.options)
                self._eye_cache = key, base
            return self._eye_cache[1]
        except (OSError, ValueError):
            return None

    @Property("QVariantMap", notify=editorChanged)
    def eyeColors(self):
        base = self._base_eyes()
        if base is None:
            return {}
        _template, targets = design_eyes(base, self.options)
        return {EYE_MATERIALS[material]: "#%02X%02X%02X" % color for material, color in targets.items()}

    @Slot(str)
    def setEyeSource(self, choice):
        skin = self.current_skin()
        if choice == "selected" and skin:
            source = skin.relative
        elif choice == "reference":
            source = ""
        elif choice == "preset":
            source = "@preset"
        elif choice == "legacy" and self.hasLegacyEyes:
            source = "@legacy"
        else:
            return
        self.endStyleEdit()
        self._change_style(eyeReference=source, eyeBase={}, eyesEnabled=bool(source or self.reference_skin()),
                           **{key: "" for key in EYE_MATERIALS.values()}, eyePixels={})

    @Slot()
    def openEyes(self):
        skin = self.current_skin()
        if not skin:
            return
        self.closeEditor()
        self._editor_mode, self._editor_relative = "eyes", skin.relative
        self._redraw_eyes()
        self._refresh_preview()

    def _redraw_eyes(self):
        base = self._base_eyes()
        if base:
            self._editor_error = ""
            template, _ = design_eyes(base, self.options)
            self._set_editor_image(eye_canvas(template))
        else:
            self._editor_error = "Choose a valid eye reference or the preset"
            self._editor_image = QImage()
            self.editorChanged.emit()

    @Slot(int, int, str, bool)
    def paintEye(self, x, y, material, restore):
        if self._editor_mode != "eyes" or material not in EYE_TOOLS:
            return
        if not (0 <= x < 8 and 0 <= y < 8):
            self._stroke_last = None
            return
        current = eye_coordinates(self.options["eyePixels"])
        painted = dict(current)
        for px, py in self._stroke_points(x + 8, y + 8):
            coordinate = (px, py)
            if not is_eye_feature_coordinate(*coordinate):
                continue
            for target in (coordinate, mirrored_eye_coordinate(coordinate)) if self.options["eyeMirror"] else (coordinate,):
                if restore:
                    painted.pop(target, None)
                else:
                    painted[target] = material
        if painted != current:
            self.beginStyleEdit()
            # Editing a design freezes which reference supplies its shape.
            self._change_style(eyePixels={f"{x},{y}": m for (x, y), m in painted.items()},
                               eyesEnabled=True, **self._pin_eye_reference())

    def _pin_eye_reference(self):
        reference = self.reference_skin() or self.current_skin()
        return {"eyeReference": reference.relative} if not self.options["eyeReference"] and reference else {}

    @Slot()
    def endEyeStroke(self):
        self._stroke_last = None
        self.endStyleEdit()

    @Slot(str)
    def resetEyeColor(self, name):
        if name in EYE_MATERIALS.values():
            self._change_style(**{name: ""})

    def _saved_palettes(self):
        palettes = self.settings["savedPalettes"].setdefault(str(self.source), {})
        return palettes if isinstance(palettes, dict) else {}

    @Property("QVariantList", notify=styleChanged)
    def savedPalettes(self):
        return [{"name": name, "colors": colors} for name, colors in sorted(self._saved_palettes().items())
                if isinstance(colors, dict)]

    @Property("QVariantMap", notify=styleChanged)
    def palettePreview(self):
        options = self.styleOptions
        return {
            material + "Color": options[material + "Color"]
            for material in ("hair", "skin", "outfit", "accessory")
            if options[material + "Enabled"] and options.get(material + "TargetAvailable", True)
        }

    @Slot(str, result=str)
    def savePalette(self, name):
        name = name.strip()
        if not name or len(name) > 60 or not name.isprintable():
            return "Enter a palette name."
        palettes = self._saved_palettes()
        if name in palettes:
            return "That palette name is already used."
        colors = self.palettePreview
        if not colors:
            return "Choose at least one style color first."
        palettes[name] = colors
        if not self._save_settings():
            palettes.pop(name)
            return "Couldn’t save the palette."
        self.styleChanged.emit()
        return ""

    @Slot(str, str)
    def applyPalette(self, name, only):
        colors = self._saved_palettes().get(name)
        if not isinstance(colors, dict):
            return
        change = {}
        for material in ("hair", "skin", "outfit", "accessory"):
            key = material + "Color"
            if (only and key != only) or key not in colors:
                continue
            try:
                color = "#%02X%02X%02X" % parse_hex_color(colors[key])
            except (ValueError, AttributeError, TypeError):
                continue
            change.update({key: color, material + "Enabled": True})
            if material in ("hair", "skin"):
                change[material + "Mode"] = "custom"
        self.endStyleEdit()
        self._change_style(**change)

    @Property(str, notify=editorChanged)
    def editingFavoriteEye(self):
        return self._favorite_eye_name

    def _restore_eye_session_options(self, snapshot):
        self.options = dict(snapshot["options"])
        self._hair_hsl = snapshot["hsl"]
        self._extra_hsl = dict(snapshot["extra_hsl"])
        self.styleChanged.emit()

    @Slot(str)
    def editFavoriteEye(self, name):
        saved = self._eye_designs().get(name)
        if not isinstance(saved, dict) or not self.current_skin():
            return
        self.openEyes()
        self._favorite_eye_original = self._style_snapshot()
        self._favorite_eye_name = name
        self.loadEyeDesign(name)
        self._favorite_eye_undo.clear()
        self.historyChanged.emit()
        self.editorChanged.emit()

    @Slot(int)
    def nudgeEyes(self, step):
        self._change_style(eyeOffset=max(-2, min(2, self.options["eyeOffset"] + step)))

    def _eye_designs(self):
        designs = self.settings["eyeDesigns"].get(str(self.source))
        if not isinstance(designs, dict):
            designs = {}
            self.settings["eyeDesigns"][str(self.source)] = designs
        return designs

    @Property("QStringList", notify=styleChanged)
    def eyeDesignNames(self):
        return sorted(self._eye_designs())

    @Slot(str, result=str)
    @Slot(str, bool, result=str)
    def saveEyeDesign(self, name, replace=False):
        name = name.strip()[:60]
        if not name or not name.isprintable():
            return "Enter a favorite name."
        self.endEyeStroke()
        designs = self._eye_designs()
        if name in designs and not (replace and name == self._favorite_eye_name):
            return "That favorite name is already used."
        base = self._base_eyes()
        if base is None or not design_eyes(base, self.options)[0].features:
            return "Paint at least one eye pixel before saving."
        keys = ("eyeMirror", "eyePixels", "eyesOverBangs", "keep3DLashes", *EYE_MATERIALS.values())
        previous = designs.get(name)
        designs[name] = {
            **{key: self.options[key] for key in keys},
            "eyeBase": freeze_eye_template(base),
            "eyeReference": "@saved:" + name,
        }
        if not self._save_settings():
            if previous is None:
                designs.pop(name)
            else:
                designs[name] = previous
            return "Couldn’t save the favorite."
        self.styleChanged.emit()
        return ""

    @Slot(str)
    def loadEyeDesign(self, name):
        saved = self._eye_designs().get(name)
        if isinstance(saved, dict):
            self.endStyleEdit()
            design = clean_style(saved)
            keys = ("eyeReference", "eyeBase", "eyeMirror", "eyePixels", *EYE_MATERIALS.values())
            settings = {key: design[key] for key in (*keys, "eyesOverBangs", "keep3DLashes") if key in saved}
            self._change_style(eyesEnabled=True, **settings)

    @Slot(result=bool)
    def setReference(self):
        skin = self.current_skin()
        if skin:
            self.endStyleEdit()
            before = self.reference_relative
            previous_palette = self._reference_hair, self._reference_skin
            self.reference_relative = skin.relative
            self._read_reference()
            if not self._reference_skin:
                self.reference_relative = before
                self._reference_hair, self._reference_skin = previous_palette
                self._status = "Choose a reference with a visible face"
                self.statusChanged.emit()
                return False
            if before != self.reference_relative:
                self._undo.append(("reference", "", before, self.reference_relative))
                self._redo.clear()
                self.historyChanged.emit()
            self._reference_changed()
            self._refresh_preview()
            self._schedule_save()
            return True
        return False

    def _set_style_reference(self, relative):
        self.reference_relative = relative
        self._read_reference()
        self._reference_changed()

    def _reference_changed(self):
        if self.options["hairMode"] == "reference":
            self._hair_hsl = self._hex_hsl(self._effective_hair_color())
        if self.options["skinMode"] == "reference":
            self._extra_hsl.pop("skinColor", None)
        self.model.replace(self.visible_indexes)
        if self._status_filter == "gameApproved" and not self._editor_mode and self.current_skin():
            self.apply_filters(changed_relative=self.current_skin().relative)
        self.styleChanged.emit()
        self.statusChanged.emit()

    def _effective_hair_color(self):
        if self.options["hairMode"] == "reference" and self._reference_hair:
            return self._reference_hair
        return self.options["hairColor"]

    def _sync_hsl(self):
        self._hair_hsl = self._hex_hsl(self._effective_hair_color())
        self._extra_hsl.clear()

    @staticmethod
    def _hex_hsl(value):
        hue, lightness, saturation = colorsys.rgb_to_hls(*(c / 255 for c in parse_hex_color(value)))
        return hue * 360, saturation * 100, lightness * 100

    def _read_reference(self):
        self._reference_hair = ""
        self._reference_skin = ""
        skin = self.reference_skin()
        if skin:
            try:
                texture, _ = self._get_materials(skin)
                tone = reference_skin_tone(texture)
                self._reference_skin = "#%02X%02X%02X" % tone if tone is not None else ""
                self._reference_hair = self._sample_detected_hair(skin)
            except (OSError, ValueError):
                pass

    def _sample_detected_hair(self, skin):
        if self.picker.details(skin.relative)["hair_mode"] == "none":
            return ""
        texture, auto = self._get_materials(skin)
        # Use the same final categories as the color area editor and the recolorer. A
        # bow, scalp highlight, or corrected false positive isn't a hair swatch.
        corrected = apply_category_overrides(auto, self.picker.get_corrections(skin.relative))
        try:
            return "#%02X%02X%02X" % representative_hair_color(texture, hair_mask=corrected.hair)
        except ValueError:
            return ""

    def _style_snapshot(self):
        return {"options": dict(self.options),
                "hsl": self._hair_hsl, "extra_hsl": dict(self._extra_hsl)}

    def _stage_style(self, relative, options):
        self.picker.stage_style(relative, options)
        self._skin_style_dirty = True

    def _restore_style(self, relative, snapshot):
        self._stage_style(relative, snapshot["options"])
        if self._style_relative != relative:
            return
        self.options = dict(snapshot["options"])
        self._hair_hsl = (self._hex_hsl(self._effective_hair_color()) if self.options["hairMode"] == "reference"
                          else snapshot["hsl"])
        self._extra_hsl = dict(snapshot["extra_hsl"])
        self.styleChanged.emit()
        if self._editor_mode == "eyes":
            self._redraw_eyes()

    def _record_style(self, before):
        after = self._style_snapshot()
        if before != after and self._favorite_eye_original is not None:
            self._favorite_eye_undo.append(before)
            self._favorite_eye_redo.clear()
            self.historyChanged.emit()
        elif before != after and self._style_relative is not None:
            self._stage_style(self._style_relative, after["options"])
            self._undo.append(("style", self._style_relative, before, after))
            self._redo.clear()
            self.historyChanged.emit()
            self._schedule_save()

    @Slot()
    def beginStyleEdit(self):
        if self._style_edit_before is None:
            self._style_edit_before = self._style_snapshot()

    @Slot()
    def endStyleEdit(self):
        if self._style_edit_before is not None:
            before, self._style_edit_before = self._style_edit_before, None
            self._record_style(before)
            for name in ("hairColor", "skinColor", "outfitColor", "accessoryColor", *EYE_MATERIALS.values()):
                color = self.options[name]
                if self._favorite_eye_original is None and color and before["options"][name] != color:
                    self._remember_color(color)

    def _change_style(self, **change):
        if self._style_relative is None or all(self.options.get(k) == v for k, v in change.items()):
            return
        before = self._style_snapshot()
        self.options.update(change)
        if "hairColor" in change or "hairMode" in change:
            self._hair_hsl = self._hex_hsl(self._effective_hair_color())
        for name in change:
            self._extra_hsl.pop(name, None)
        if "eyeReference" in change:
            for name in EYE_MATERIALS.values():
                self._extra_hsl.pop(name, None)
        if "skinMode" in change:
            self._extra_hsl.pop("skinColor", None)
        if self._style_edit_before is None:
            self._record_style(before)
        self.styleChanged.emit()
        if self._editor_mode == "eyes":
            self._redraw_eyes()
        if not self._preview_timer.isActive():
            self._preview_timer.start()

    @Slot(str, bool)
    def setStyleToggle(self, name, enabled):
        if isinstance(DEFAULT_STYLE.get(name), bool):
            if name == "eyesEnabled" and enabled and not self.hasEyeReference:
                return
            if name == "hairEnabled" and enabled and not self.styleOptions["hairTargetAvailable"]:
                self._change_style(hairEnabled=True, hairMode="custom")
                return
            if name == "skinEnabled" and enabled and not self.styleOptions["skinTargetAvailable"]:
                self._change_style(skinEnabled=True, skinMode="custom")
                return
            self._change_style(**{name: enabled})

    @Slot(str)
    def setSkinMode(self, mode):
        if mode in ("reference", "custom"):
            self._change_style(skinMode=mode)

    @Slot(str, str)
    def setColor(self, name, value):
        if name not in ("hairColor", "skinColor", "outfitColor", "accessoryColor", *EYE_MATERIALS.values()):
            return
        try:
            color = "#%02X%02X%02X" % parse_hex_color(value)
        except ValueError:
            self._status = "Use a hex color like #A26EBB"
            self.statusChanged.emit()
            self.styleChanged.emit()
            return
        if name in EYE_MATERIALS.values():
            self._change_style(**{name: color, "eyesEnabled": True}, **self._pin_eye_reference())
            self._remember_color(color)
            return
        change = {name: color, name.removesuffix("Color") + "Enabled": True}
        if name == "skinColor":
            change["skinMode"] = "custom"
        elif name == "hairColor":
            change["hairMode"] = "custom"
        self._change_style(**change)
        self._remember_color(color)

    @Property("QStringList", notify=styleChanged)
    def recentColors(self):
        items = self.settings.get("recentColors")
        if not isinstance(items, list):
            return []
        result = []
        for item in items[:6]:
            if isinstance(item, str):
                try:
                    result.append("#%02X%02X%02X" % parse_hex_color(item))
                except ValueError:
                    pass
        return result

    def _remember_color(self, color):
        recent = [color, *(stored for stored in self.recentColors if stored != color)][:6]
        if recent != self.recentColors:
            self.settings["recentColors"] = recent
            self.styleChanged.emit()
            self._schedule_save()

    @Slot(str)
    def chooseColor(self, name):
        if name in ("hairColor", "skinColor", "outfitColor", "accessoryColor", *EYE_MATERIALS.values()):
            current = self.eyeColors.get(name, "") if name in EYE_MATERIALS.values() else self.styleOptions[name]
            color = QColorDialog.getColor(QColor(current), None, "Choose a color")
            if color.isValid():
                self.setColor(name, color.name())

    @Slot(str, float)
    def setHairChannel(self, channel, value):
        if self._style_relative is None or channel not in ("hue", "saturation", "lightness"):
            return
        before = self._style_snapshot()
        hsl = list(self._hair_hsl)
        index = ("hue", "saturation", "lightness").index(channel)
        hsl[index] = min(360 if index == 0 else 100, max(0, value))
        color = "#%02X%02X%02X" % tuple(round(c * 255) for c in colorsys.hls_to_rgb(hsl[0] / 360, hsl[2] / 100, hsl[1] / 100))
        self.options.update(hairColor=color, hairEnabled=True, hairMode="custom")
        self._hair_hsl = tuple(hsl)
        if self._style_edit_before is None:
            self._record_style(before)
        self.styleChanged.emit()
        if not self._preview_timer.isActive():
            self._preview_timer.start()

    @Slot(str, str, float)
    def setColorChannel(self, name, channel, value):
        if name == "hairColor":
            self.setHairChannel(channel, value)
            return
        channels = self.colorChannels.get(name)
        order = ("hue", "saturation", "lightness")
        if channels is None or channel not in order:
            return
        hsl = [channels[key] for key in order]
        hsl[order.index(channel)] = min(360 if channel == "hue" else 100, max(0, value))
        color = "#%02X%02X%02X" % tuple(round(c * 255) for c in colorsys.hls_to_rgb(hsl[0] / 360, hsl[2] / 100, hsl[1] / 100))
        # While a slider is held, retain sub-RGB precision and latent hue on
        # gray colors so the next saturation change works as expected.
        own_edit = self._style_edit_before is None
        if own_edit:
            self.beginStyleEdit()
        if name in EYE_MATERIALS.values():
            self._change_style(**{name: color, "eyesEnabled": True}, **self._pin_eye_reference())
        else:
            extras = {"skinMode": "custom"} if name == "skinColor" else {}
            self._change_style(**{name: color, name.removesuffix("Color") + "Enabled": True}, **extras)
        self._extra_hsl[name] = tuple(hsl)
        self.styleChanged.emit()
        if own_edit:
            self.endStyleEdit()

    @Slot(str)
    def resetMaterialColor(self, material):
        if material == "hair":
            if self._reference_hair:
                self.useReferenceHair()
            else:
                self._change_style(hairColor=DEFAULT_STYLE["hairColor"], hairEnabled=False)
        elif material == "skin":
            self._change_style(skinMode="reference", skinEnabled=bool(self._reference_skin))
        elif material in ("outfit", "accessory"):
            self._change_style(**{material + "Enabled": False})

    @Slot()
    def useReferenceHair(self):
        if self._reference_hair:
            self._change_style(hairMode="reference", hairEnabled=True)

    @Slot(result=bool)
    def sampleHair(self):
        skin = self.current_skin()
        if skin:
            try:
                color = self._sample_detected_hair(skin)
            except (OSError, ValueError):
                color = ""
            if color:
                self.setColor("hairColor", color)
                return True
            else:
                self._status = "No visible hair to sample in this skin"
                self.statusChanged.emit()
        return False

    @Slot(result=bool)
    def sampleSkinTone(self):
        skin = self.current_skin()
        if skin:
            try:
                with Image.open(skin.path) as image:
                    self.setColor("skinColor", "#%02X%02X%02X" % make_face_template(image).skin_color)
                    return True
            except (OSError, ValueError):
                self._status = "Couldn’t sample this skin"
                self.statusChanged.emit()
        return False

    @Slot()
    def chooseSource(self):
        path = QFileDialog.getExistingDirectory(None, "Choose your skin wardrobe", str(self.source.parent))
        if path:
            self.flush()
            self.load_source(Path(path))
            self._schedule_save()


def initialize_viewport():
    directory = Path(__file__).resolve().with_name("viewport")
    if not (directory / "dist" / "viewport.js").is_file():
        return None
    try:
        from PySide6.QtWebEngineQuick import QtWebEngineQuick
        QtWebEngineQuick.initialize()
    except (ImportError, RuntimeError):
        return None
    return directory / "index.html"


def keep_window_on_screen(window):
    """Fit the restored window to the current monitor's usable space."""
    minimum_width = window.minimumWidth()
    minimum_height = window.minimumHeight()
    screen = None

    def fit():
        if screen is None or window.visibility() != QQuickWindow.Visibility.Windowed:
            return
        area = screen.availableGeometry()
        if area.isEmpty():
            return
        window.setMinimumWidth(min(minimum_width, area.width()))
        window.setMinimumHeight(min(minimum_height, area.height()))
        bounds = window.geometry()
        width = min(bounds.width(), area.width())
        height = min(bounds.height(), area.height())
        x = max(area.x(), min(bounds.x(), area.x() + area.width() - width))
        y = max(area.y(), min(bounds.y(), area.y() + area.height() - height))
        fitted = QRect(x, y, width, height)
        if bounds != fitted:
            window.setGeometry(fitted)

    def fit_later():
        QTimer.singleShot(0, fit)

    def change_screen(next_screen):
        nonlocal screen
        if screen is not None:
            screen.availableGeometryChanged.disconnect(fit_later)
        screen = next_screen
        if screen is not None:
            screen.availableGeometryChanged.connect(fit_later)
        fit_later()

    window.screenChanged.connect(change_screen)
    window.visibilityChanged.connect(fit_later)
    change_screen(window.screen())
    fit()


def decorate_windows_frame(window):
    """Give the custom header a native compositor shadow and rounded corners."""
    from ctypes import byref, c_int, sizeof, windll
    from ctypes.wintypes import HWND

    hwnd = HWND(window.winId())
    # Qt's frameless window omits these style bits. Windows uses them to
    # recognize resizable, maximizable windows during a native drag.
    style_index = -16  # GWL_STYLE
    snap_styles = 0x00040000 | 0x00010000  # WS_THICKFRAME | WS_MAXIMIZEBOX
    user32 = windll.user32
    style = user32.GetWindowLongW(hwnd, style_index)
    user32.SetWindowLongW(hwnd, style_index, style | snap_styles)
    # Refresh the non-client frame without moving, resizing, or activating it.
    user32.SetWindowPos(hwnd, None, 0, 0, 0, 0, 0x0037)
    # A thin extended frame lets DWM shadow the window without drawing a title bar.
    margins = (c_int * 4)(1, 1, 1, 1)
    windll.dwmapi.DwmExtendFrameIntoClientArea(hwnd, byref(margins))
    # Windows 11 honors the corner preference for normal, restored windows.
    corner_preference = c_int(2)  # DWMWCP_ROUND
    windll.dwmapi.DwmSetWindowAttribute(hwnd, 33, byref(corner_preference), sizeof(corner_preference))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", type=Path)
    parser.add_argument("--state-directory", type=Path)
    parser.add_argument("--check-launch", action="store_true", help="Exit after rendering one frame on an Offstage test desktop")
    parser.add_argument("--software-preview", action="store_true", help="Use the original preview renderer")
    parser.add_argument("--require-webgl", action="store_true", help="Require a rendered WebGL frame during --check-launch")
    args = parser.parse_args()
    if args.check_launch and (not os.environ.get("OFFSTAGE_DESKTOP") or args.state_directory is None):
        parser.error("--check-launch requires Offstage and an isolated --state-directory")
    if args.require_webgl and not args.check_launch:
        parser.error("--require-webgl is only for --check-launch")
    os.environ.setdefault("QT_QUICK_CONTROLS_STYLE", "Basic")
    viewport_path = None if args.software_preview else initialize_viewport()
    if args.require_webgl and viewport_path is None:
        parser.error("Build the local viewport and install Qt WebEngine first")
    if sys.platform == "win32":
        from ctypes import windll
        windll.shell32.SetCurrentProcessExplicitAppUserModelID("DailyDress.Styler")
    app = QApplication(sys.argv)
    app.setWindowIcon(QIcon(str(Path(__file__).with_name("qml") / "icons" / "daily-dress.ico")))
    bridge = StudioBridge(source=args.source, state_directory=args.state_directory, viewport_path=viewport_path)
    app.aboutToQuit.connect(bridge.flush)
    app.aboutToQuit.connect(bridge.shutdown)
    engine = QQmlApplicationEngine()
    engine.addImageProvider("skins", SkinImages(bridge))
    engine.rootContext().setContextProperty("studio", bridge)
    errors = []
    engine.warnings.connect(lambda messages: errors.extend(message.toString() for message in messages))
    engine.load(str(Path(__file__).with_name("qml") / "DailyDressStudio.qml"))
    if not engine.rootObjects():
        bridge.shutdown()
        return 1
    window = engine.rootObjects()[0]
    if app.platformName() == "windows":
        decorate_windows_frame(window)
        keep_window_on_screen(window)
    if args.check_launch:
        def check():
            webgl_ready = bridge._viewport_preview_active
            if (not bridge.previewBusy and not bridge.stage_image().isNull()
                    and (webgl_ready or not args.require_webgl)):
                rendered = isinstance(window, QQuickWindow) and not window.grabWindow().isNull()
                success = rendered and not errors and not bridge.previewError
                print(f"Daily Dress native launch: {'OK' if success else 'FAILED'} | {app.platformName()} | "
                      f"{os.environ['OFFSTAGE_DESKTOP']} | {bridge.reviewReviewed} reviewed / "
                      f"{bridge.reviewRemaining} left | {'WebGL' if webgl_ready else 'software'}", flush=True)
                app.exit(0 if success else 1)
            else:
                QTimer.singleShot(50, check)
        QTimer.singleShot(400, check)
        QTimer.singleShot(10000, lambda: app.exit(1))
    return app.exec()


if __name__ == "__main__":
    raise SystemExit(main())
