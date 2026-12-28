package dev.roses.dailydress.client;

import com.google.gson.JsonParser;
import com.mojang.serialization.JsonOps;
import com.wildfire.api.uvs.UVDirection;
import com.wildfire.api.uvs.UVQuad;
import com.wildfire.common.config.UVs;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.nio.file.Files;
import java.nio.file.Path;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class UvProfilesTest {
    @TempDir Path config;

    @Test
    void importsSavedWrapAndKeepsOverridesSeparateFromDefault() throws Exception {
        Path file = config.resolve("profiles.json");
        UVQuad imported = new UVQuad(12, 13, 16, 18);
        UVQuad custom = new UVQuad(12, 14, 16, 19);
        UVQuad newDefault = new UVQuad(12, 15, 16, 20);
        UvProfiles profiles = new UvProfiles(file);
        Path source = config.resolve("female-gender.json");
        Files.writeString(source, configJson(imported));
        profiles.importDefault(source);

        UVs draft = UvProfiles.copy(profiles.wrapFor("spring"));
        draft.skin().left().update(layout -> {
            var edited = layout.copy();
            edited.put(UVDirection.NORTH, custom);
            return edited;
        });
        assertEquals(imported, front(profiles.wrapFor("spring")));
        profiles.saveSkin("spring", draft);
        profiles.saveDefault(wrap(newDefault));

        UvProfiles reopened = new UvProfiles(file);
        assertTrue(reopened.hasOverride("spring"));
        assertEquals(custom, front(reopened.wrapFor("spring")));
        assertEquals(newDefault, front(reopened.wrapFor("winter")));
        reopened.useDefault("spring");

        UvProfiles reset = new UvProfiles(file);
        assertFalse(reset.hasOverride("spring"));
        assertEquals(newDefault, front(reset.wrapFor("spring")));
    }

    private static UVQuad front(UVs wrap) {
        return wrap.skin().left().get().get(UVDirection.NORTH);
    }

    private static UVs wrap(UVQuad front) {
        return UVs.CODEC.parse(JsonOps.INSTANCE, JsonParser.parseString(configJson(front))
                .getAsJsonObject().get("uvs")).getOrThrow();
    }

    private static String configJson(UVQuad front) {
        return """
                {"uvs":{"skin":{"left":{"north":[%d,%d,%d,%d]},"right":{}},"overlay":{"left":{},"right":{}}}}
                """.formatted(front.x1(), front.y1(), front.x2(), front.y2());
    }
}