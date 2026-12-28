package dev.roses.dailydress.client;

import com.google.gson.GsonBuilder;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.mojang.serialization.JsonOps;
import com.wildfire.api.client.WildfireClientAPI;
import com.wildfire.common.config.UVs;
import com.wildfire.common.entities.EntityConfigHolder;
import dev.roses.dailydress.DailyDress;
import net.fabricmc.loader.api.FabricLoader;
import net.minecraft.client.Minecraft;
import net.minecraft.client.player.LocalPlayer;
import net.minecraft.world.entity.LivingEntity;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;

public final class UvProfiles {
    private static UUID account;
    private static UvProfiles profiles;
    private static boolean loadFailed;

    private final Path file;
    private UVs defaultWrap;
    private Map<String, UVs> overrides = new LinkedHashMap<>();

    UvProfiles(Path file) throws IOException {
        this.file = file;
        if (Files.exists(file)) {
            try (var reader = Files.newBufferedReader(file)) {
                JsonObject json = JsonParser.parseReader(reader).getAsJsonObject();
                defaultWrap = UVs.CODEC.parse(JsonOps.INSTANCE, json.get("default")).getOrThrow();
                for (var entry : json.getAsJsonObject("skins").entrySet()) {
                    overrides.put(entry.getKey(), UVs.CODEC.parse(JsonOps.INSTANCE, entry.getValue()).getOrThrow());
                }
            }
        }
    }

    private static UvProfiles forPlayer(LocalPlayer player) {
        if (!player.getUUID().equals(account)) {
            account = player.getUUID();
            profiles = null;
            loadFailed = false;
            try {
                profiles = new UvProfiles(FabricLoader.getInstance().getConfigDir()
                        .resolve("daily-dress/uv-profiles").resolve(account + ".json"));
            } catch (IOException | RuntimeException exception) {
                loadFailed = true;
                DailyDress.LOGGER.error("Could not read Daily Dress UV profiles", exception);
            }
        }
        return profiles;
    }

    static UvProfiles open(LocalPlayer player) throws IOException {
        UvProfiles current = forPlayer(player);
        if (loadFailed) throw new IOException("Could not read your saved UV profiles");
        if (current.defaultWrap == null) {
            Path settings = FabricLoader.getInstance().getConfigDir()
                    .resolve("FemaleGenderMod").resolve(player.getUUID() + ".json");
            if (Files.exists(settings)) {
                current.importDefault(settings);
            } else {
                var holder = WildfireClientAPI.players().get(player.getUUID());
                if (holder == null) throw new IOException("Female Gender Mod is still loading your player settings");
                current.saveDefault(holder.uvs());
            }
        }
        return current;
    }

    void importDefault(Path settings) throws IOException {
        try (var reader = Files.newBufferedReader(settings)) {
            var json = JsonParser.parseReader(reader).getAsJsonObject();
            UVs savedWrap = json.has("uvs")
                    ? UVs.CODEC.parse(JsonOps.INSTANCE, json.get("uvs")).getOrThrow()
                    : UVs.LEGACY_CODEC.codec().parse(JsonOps.INSTANCE, json).getOrThrow();
            saveDefault(savedWrap);
        }
    }

    static String skinKey(LocalPlayer player) {
        var skin = player.getSkin();
        return skin.body().texturePath() + "|" + skin.model().name();
    }

    public static UVs forRender(EntityConfigHolder<?> holder, LivingEntity entity) {
        Minecraft minecraft = Minecraft.getInstance();
        if (!(entity instanceof LocalPlayer player) || player != minecraft.player) return holder.uvs();
        var current = forPlayer(player);
        if (current == null || current.defaultWrap == null) return holder.uvs();
        String key = skinKey(player);
        if (minecraft.gui.screen() instanceof UvWrapScreen screen) {
            UVs draft = screen.preview(key);
            if (draft != null) return draft;
        }
        return current.wrapFor(key);
    }

    static UVs copy(UVs wrap) {
        return UVs.CODEC.parse(JsonOps.INSTANCE, UVs.CODEC.encodeStart(JsonOps.INSTANCE, wrap).getOrThrow()).getOrThrow();
    }

    UVs wrapFor(String key) {
        return overrides.getOrDefault(key, defaultWrap);
    }

    boolean hasOverride(String key) {
        return overrides.containsKey(key);
    }

    void saveDefault(UVs wrap) throws IOException {
        save(copy(wrap), overrides);
    }

    void saveSkin(String key, UVs wrap) throws IOException {
        Map<String, UVs> edited = new LinkedHashMap<>(overrides);
        edited.put(key, copy(wrap));
        save(defaultWrap, edited);
    }

    void useDefault(String key) throws IOException {
        Map<String, UVs> edited = new LinkedHashMap<>(overrides);
        edited.remove(key);
        save(defaultWrap, edited);
    }

    private void save(UVs nextDefault, Map<String, UVs> nextOverrides) throws IOException {
        JsonObject json = new JsonObject();
        json.add("default", UVs.CODEC.encodeStart(JsonOps.INSTANCE, nextDefault).getOrThrow());
        JsonObject skins = new JsonObject();
        nextOverrides.forEach((key, wrap) -> skins.add(key, UVs.CODEC.encodeStart(JsonOps.INSTANCE, wrap).getOrThrow()));
        json.add("skins", skins);

        Files.createDirectories(file.getParent());
        Path temporary = Files.createTempFile(file.getParent(), "uv-profiles-", ".tmp");
        try {
            try (var writer = Files.newBufferedWriter(temporary)) {
                new GsonBuilder().setPrettyPrinting().create().toJson(json, writer);
            }
            Files.move(temporary, file, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
        } finally {
            Files.deleteIfExists(temporary);
        }
        defaultWrap = nextDefault;
        overrides = nextOverrides;
    }
}
