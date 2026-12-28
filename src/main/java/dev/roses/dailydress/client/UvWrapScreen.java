package dev.roses.dailydress.client;

import com.wildfire.api.uvs.UVDirection;
import com.wildfire.api.uvs.UVLayout;
import com.wildfire.api.uvs.UVQuad;
import com.wildfire.common.config.UVs;
import com.wildfire.common.config.value.ConfigValue;
import dev.roses.dailydress.DailyDress;
import net.minecraft.client.Minecraft;
import net.minecraft.client.gui.GuiGraphicsExtractor;
import net.minecraft.client.gui.GuiPipeline;
import net.minecraft.client.gui.components.Button;
import net.minecraft.client.gui.screens.Screen;
import net.minecraft.client.gui.screens.social.EntityPortraitWidget;
import net.minecraft.client.input.MouseButtonEvent;
import net.minecraft.client.player.LocalPlayer;
import net.minecraft.network.chat.Component;
import net.minecraft.resources.Identifier;

import java.io.IOException;

public final class UvWrapScreen extends Screen {
    private static final int TEXTURE_SIZE = 64;
    private static final int ACCENT = 0xffecaae9;
    private static final int MUTED = 0xffc7bdcd;
    private static final UVDirection[] FACES = {
            UVDirection.NORTH, UVDirection.UP, UVDirection.DOWN, UVDirection.EAST, UVDirection.WEST
    };
    private enum Drag { NONE, PAN, MOVE, START, END }

    private final Screen parent;
    private final LocalPlayer player;
    private final String skinKey;
    private final Identifier texture;
    private final UvProfiles profiles;
    private UVs draft;
    private boolean overlay;
    private boolean right;
    private int face;
    private int left;
    private int top;
    private int canvasWidth;
    private int canvasHeight;
    private int previewWidth;
    private double scale;
    private double offsetX;
    private double offsetY;
    private Drag drag = Drag.NONE;
    private int dragU;
    private int dragV;
    private UVQuad dragQuad;
    private Button saveSkin;
    private Button saveDefault;
    private Button useDefault;
    private String status = "";

    static void open(Minecraft minecraft) {
        open(minecraft, null);
    }

    public static void open(Minecraft minecraft, Screen parent) {
        if (minecraft.player == null) return;
        try {
            minecraft.gui.setScreen(new UvWrapScreen(parent, minecraft.player, UvProfiles.open(minecraft.player)));
        } catch (IOException | RuntimeException exception) {
            DailyDress.LOGGER.warn("Could not open the UV editor", exception);
            minecraft.player.sendSystemMessage(Component.literal("Could not open the UV editor. " +
                    exception.getMessage()));
        }
    }

    private UvWrapScreen(Screen parent, LocalPlayer player, UvProfiles profiles) {
        super(Component.literal("Daily Dress · UV Wrap"));
        this.parent = parent;
        this.player = player;
        this.profiles = profiles;
        skinKey = UvProfiles.skinKey(player);
        texture = player.getSkin().body().texturePath();
        reload();
    }

    UVs preview(String key) {
        return skinKey.equals(key) ? draft : null;
    }

    @Override
    protected void init() {
        left = 10;
        top = 50;
        previewWidth = Math.min(220, Math.max(90, width / 3));
        canvasWidth = width - left * 3 - previewWidth;
        canvasHeight = height - top - 46;
        resetView();

        button("Base skin", left, 23, 78, b -> {
            overlay = !overlay;
            b.setMessage(Component.literal(overlay ? "Outer layer" : "Base skin"));
        });
        button("Left", left + 82, 23, 54, b -> {
            right = !right;
            b.setMessage(Component.literal(right ? "Right" : "Left"));
        });
        button(faceName(), left + 140, 23, 62, b -> {
            face = (face + 1) % FACES.length;
            b.setMessage(Component.literal(faceName()));
        });
        button("Reset view", width - 86, 23, 76, b -> resetView());

        int buttonWidth = (width - 2 * left - 8) / 3;
        saveSkin = button("Save for This Skin", left, height - 30, buttonWidth, b -> save(false));
        saveDefault = button("Save as Default", left + buttonWidth + 4, height - 30,
                buttonWidth, b -> save(true));
        useDefault = button("Use Default", left + (buttonWidth + 4) * 2, height - 30,
                buttonWidth, b -> removeOverride());
        updateButtons();
    }

    @Override
    public void tick() {
        updateButtons();
    }

    private void updateButtons() {
        boolean sameSkin = minecraft.player == player && skinKey.equals(UvProfiles.skinKey(player));
        saveSkin.active = sameSkin;
        saveDefault.active = sameSkin;
        useDefault.active = sameSkin && profiles.hasOverride(skinKey);
        if (!sameSkin) status = "Skin changed. Reopen the editor to edit it.";
    }

    private Button button(String label, int x, int y, int w, Button.OnPress press) {
        return addRenderableWidget(Button.builder(Component.literal(label), press).bounds(x, y, w, 20).build());
    }

    @Override
    public void extractRenderState(GuiGraphicsExtractor graphics) {
        graphics.fill(0, 0, width, height, 0xff211b26);
        graphics.text(font, title, left, 9, 0xffffffff);
        int previewX = left * 2 + canvasWidth;
        graphics.fill(previewX, top, width - left, top + canvasHeight, 0xff312639);
        graphics.centeredText(font, "Live preview", previewX + previewWidth / 2, top + 6, MUTED);

        if (minecraft.player == player) {
            EntityPortraitWidget.extractEntityInInventoryFollowsMouse(graphics,
                    previewX, top + 18, width - left, top + canvasHeight,
                    Math.max(12, (canvasHeight - 22) / 2.3f), 0.0625f, player);
        }

        graphics.fill(left, top, left + canvasWidth, top + canvasHeight, 0xff151118);
        graphics.enableScissor(left, top, left + canvasWidth, top + canvasHeight);
        int size = (int) Math.round(TEXTURE_SIZE * scale);
        graphics.blit(GuiPipeline.TEXTURED, texture, screenX(0), screenY(0), 0, 0,
                size, size, TEXTURE_SIZE, TEXTURE_SIZE, TEXTURE_SIZE, TEXTURE_SIZE);
        drawQuad(graphics);
        graphics.disableScissor();

        String hint = status.isEmpty()
                ? (profiles.hasOverride(skinKey) ? "Custom" : "Using Default") +
                  "  ·  Scroll to zoom  ·  Right-drag to pan"
                : status;
        graphics.text(font, font.plainSubstrByWidth(hint, width - left * 2), left, height - 42, MUTED);
        super.extractRenderState(graphics);
    }

    private void drawQuad(GuiGraphicsExtractor graphics) {
        UVQuad quad = quad();
        if (quad.equals(UVQuad.UNUSED)) return;
        int startX = screenX(quad.x1());
        int startY = screenY(quad.y1());
        int endX = screenX(quad.x2());
        int endY = screenY(quad.y2());
        int x1 = Math.min(startX, endX);
        int x2 = Math.max(startX, endX);
        int y1 = Math.min(startY, endY);
        int y2 = Math.max(startY, endY);
        graphics.fill(x1, y1, x2, y2, 0x45ecaae9);
        graphics.fill(x1, y1, x2, y1 + 1, ACCENT);
        graphics.fill(x1, y2 - 1, x2, y2, ACCENT);
        graphics.fill(x1, y1, x1 + 1, y2, ACCENT);
        graphics.fill(x2 - 1, y1, x2, y2, ACCENT);
        graphics.fill(startX - 2, startY - 2, startX + 3, startY + 3, ACCENT);
        graphics.fill(endX - 2, endY - 2, endX + 3, endY + 3, ACCENT);
    }

    @Override
    public boolean mouseScrolled(double x, double y, double scrollX, double scrollY) {
        if (!inCanvas(x, y) || scrollY == 0) return super.mouseScrolled(x, y, scrollX, scrollY);
        double oldScale = scale;
        scale = Math.clamp(scale * Math.pow(1.25, scrollY), fitScale(), 24);
        offsetX = x - left - (x - left - offsetX) * scale / oldScale;
        offsetY = y - top - (y - top - offsetY) * scale / oldScale;
        clampPan();
        return true;
    }

    @Override
    public boolean mouseClicked(MouseButtonEvent mouse, boolean doubleClick) {
        if (!inCanvas(mouse.x(), mouse.y())) return super.mouseClicked(mouse, doubleClick);
        if (mouse.isRightMouse() || mouse.isMiddleMouse()) {
            drag = Drag.PAN;
            return true;
        }
        if (!mouse.isLeftMouse()) return false;
        dragQuad = quad();
        dragU = textureX(mouse.x());
        dragV = textureY(mouse.y());
        if (dragQuad.equals(UVQuad.UNUSED)) {
            if (dragU < 0 || dragV < 0 || dragU >= TEXTURE_SIZE || dragV >= TEXTURE_SIZE) return true;
            dragQuad = new UVQuad(dragU, dragV, dragU + 1, dragV + 1);
            edit(dragQuad);
            drag = Drag.END;
        } else if (near(mouse, dragQuad.x1(), dragQuad.y1())) {
            drag = Drag.START;
        } else if (near(mouse, dragQuad.x2(), dragQuad.y2())) {
            drag = Drag.END;
        } else if (dragU >= Math.min(dragQuad.x1(), dragQuad.x2())
                && dragU <= Math.max(dragQuad.x1(), dragQuad.x2())
                && dragV >= Math.min(dragQuad.y1(), dragQuad.y2())
                && dragV <= Math.max(dragQuad.y1(), dragQuad.y2())) {
            drag = Drag.MOVE;
        }
        return true;
    }

    @Override
    public boolean mouseDragged(MouseButtonEvent mouse, double dx, double dy) {
        if (drag == Drag.NONE) return super.mouseDragged(mouse, dx, dy);
        if (drag == Drag.PAN) {
            offsetX += dx;
            offsetY += dy;
            clampPan();
            return true;
        }
        int x = Math.clamp(textureX(mouse.x()), 0, TEXTURE_SIZE);
        int y = Math.clamp(textureY(mouse.y()), 0, TEXTURE_SIZE);
        UVQuad original = dragQuad;
        if (drag == Drag.MOVE) {
            int u = Math.clamp(x - dragU, -Math.min(original.x1(), original.x2()),
                    TEXTURE_SIZE - Math.max(original.x1(), original.x2()));
            int v = Math.clamp(y - dragV, -Math.min(original.y1(), original.y2()),
                    TEXTURE_SIZE - Math.max(original.y1(), original.y2()));
            edit(new UVQuad(original.x1() + u, original.y1() + v, original.x2() + u, original.y2() + v));
        } else if (drag == Drag.START && x != original.x2() && y != original.y2()) {
            edit(new UVQuad(x, y, original.x2(), original.y2()));
        } else if (drag == Drag.END && x != original.x1() && y != original.y1()) {
            edit(new UVQuad(original.x1(), original.y1(), x, y));
        }
        return true;
    }

    @Override
    public boolean mouseReleased(MouseButtonEvent mouse) {
        if (drag == Drag.NONE) return super.mouseReleased(mouse);
        drag = Drag.NONE;
        return true;
    }

    @Override
    public void onClose() {
        minecraft.gui.setScreen(minecraft.player == player ? parent : null);
    }

    @Override
    public boolean isPauseScreen() {
        return false;
    }

    private void edit(UVQuad quad) {
        layout().update(previous -> {
            UVLayout changed = previous.copy();
            changed.put(FACES[face], quad);
            return changed;
        });
        status = "Unsaved changes";
    }

    private ConfigValue<UVLayout> layout() {
        UVs.Layer layer = overlay ? draft.overlay() : draft.skin();
        return right ? layer.right() : layer.left();
    }

    private UVQuad quad() {
        UVQuad quad = layout().get().get(FACES[face]);
        return quad == null ? UVQuad.UNUSED : quad;
    }

    private String faceName() {
        return switch (FACES[face]) {
            case NORTH -> "Front";
            case EAST -> "East";
            case WEST -> "West";
            case UP -> "Top";
            case DOWN -> "Bottom";
        };
    }

    private void save(boolean asDefault) {
        try {
            if (asDefault) {
                profiles.saveDefault(draft);
                reload();
                status = "Default saved";
            } else {
                profiles.saveSkin(skinKey, draft);
                reload();
                status = "Saved for this skin";
            }
            updateButtons();
        } catch (IOException | RuntimeException exception) {
            saveFailed(exception);
        }
    }

    private void removeOverride() {
        try {
            profiles.useDefault(skinKey);
            reload();
            status = "Using Default";
            updateButtons();
        } catch (IOException | RuntimeException exception) {
            saveFailed(exception);
        }
    }

    private void saveFailed(Exception exception) {
        DailyDress.LOGGER.warn("Could not save UV profiles", exception);
        status = "Could not save your changes";
    }

    private void reload() {
        draft = UvProfiles.copy(profiles.wrapFor(skinKey));
    }

    private double fitScale() {
        return Math.max(0.25, (Math.min(canvasWidth, canvasHeight) - 8.0) / TEXTURE_SIZE);
    }

    private void resetView() {
        scale = fitScale();
        offsetX = (canvasWidth - TEXTURE_SIZE * scale) / 2;
        offsetY = (canvasHeight - TEXTURE_SIZE * scale) / 2;
    }

    private void clampPan() {
        double size = TEXTURE_SIZE * scale;
        offsetX = Math.clamp(offsetX, Math.min(4, canvasWidth - size - 4), Math.max(4, canvasWidth - size - 4));
        offsetY = Math.clamp(offsetY, Math.min(4, canvasHeight - size - 4), Math.max(4, canvasHeight - size - 4));
    }

    private boolean inCanvas(double x, double y) {
        return x >= left && x < left + canvasWidth && y >= top && y < top + canvasHeight;
    }

    private boolean near(MouseButtonEvent mouse, int u, int v) {
        return Math.abs(mouse.x() - screenX(u)) <= 5 && Math.abs(mouse.y() - screenY(v)) <= 5;
    }

    private int screenX(int texel) {
        return (int) Math.round(left + offsetX + texel * scale);
    }

    private int screenY(int texel) {
        return (int) Math.round(top + offsetY + texel * scale);
    }

    private int textureX(double x) {
        return (int) Math.floor((x - left - offsetX) / scale);
    }

    private int textureY(double y) {
        return (int) Math.floor((y - top - offsetY) / scale);
    }
}
