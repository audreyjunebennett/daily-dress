package dev.roses.dailydress;

import com.mojang.authlib.properties.Property;
import net.lionarius.skinrestorer.SkinRestorer;
import net.lionarius.skinrestorer.skin.SkinVariant;
import net.lionarius.skinrestorer.skin.provider.SkinProvider;
import net.lionarius.skinrestorer.skin.provider.SkinProviderParameterType;
import net.lionarius.skinrestorer.util.Result;

import java.util.Optional;

/** Daily Dress supplies signed textures when equipping; login reuses the saved value. */
final class StoredOutfitProvider implements SkinProvider {
    static void register() {
        SkinRestorer.getProvidersRegistry().register(DailyDress.MOD_ID, new StoredOutfitProvider(), false);
    }

    @Override public String getProviderName() { return DailyDress.MOD_ID; }
    @Override public SkinProviderParameterType getParameterType() { return SkinProviderParameterType.CUSTOM; }
    @Override public String getArgumentName() { return "outfit"; }
    @Override public boolean hasVariantSupport() { return true; }
    @Override public boolean isRefreshable() { return false; }

    @Override
    public Result<Optional<Property>, Exception> fetchSkin(String argument, SkinVariant variant) {
        return Result.error(new UnsupportedOperationException("Equip outfits through Daily Dress"));
    }
}
