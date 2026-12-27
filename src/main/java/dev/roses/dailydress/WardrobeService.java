package dev.roses.dailydress;

import com.mojang.authlib.properties.Property;
import com.google.gson.Gson;
import net.minecraft.ChatFormatting;
import net.minecraft.network.chat.Component;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerPlayer;
import net.fabricmc.loader.api.FabricLoader;
import net.lionarius.skinrestorer.mineskin.MineskinService;
import net.lionarius.skinrestorer.skin.SkinValue;
import net.lionarius.skinrestorer.skin.SkinVariant;

import javax.imageio.ImageIO;
import java.awt.image.BufferedImage;
import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HexFormat;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.ThreadLocalRandom;
import java.util.stream.Stream;

public final class WardrobeService implements AutoCloseable {
    private static final Gson GSON = new Gson();
    private static final String METADATA_FILE = "daily-dress-wardrobe.json";
    private final DailyDress owner;
    private final Path root;
    private final Path statePath;
    private final Path flagReportPath;
    private final DailyDressState state;
    private final ExecutorService uploader = Executors.newFixedThreadPool(2, runnable -> {
        Thread thread = new Thread(runnable, "Daily Dress skin uploader");
        thread.setDaemon(true);
        return thread;
    });
    private final ConcurrentHashMap<String, CompletableFuture<Optional<Property>>> pendingUploads = new ConcurrentHashMap<>();

    public WardrobeService(DailyDress owner, Path root) {
        this.owner = owner;
        this.root = root;
        this.statePath = root.resolve("state.json");
        this.flagReportPath = root.resolve("FLAGGED OUTFITS.json");
        this.state = DailyDressState.load(statePath, DailyDress.LOGGER);
        ensureFolders();
    }

    public void ensureFolders() {
        try {
            Files.createDirectories(sharedWardrobe());
            Files.createDirectories(personalWardrobes());
        } catch (IOException exception) {
            DailyDress.LOGGER.error("Could not create Daily Dress wardrobe folders", exception);
        }
    }

    public void dressAfterSleep(ServerPlayer player) {
        if (owner.config().isEnabled(player.getUUID())) {
            boolean returningFromPajamas = isInPajamas(player);
            if (!returningFromPajamas) {
                state.missedNight.remove(player.getUUID().toString());
                state.save(statePath, DailyDress.LOGGER);
            }
            dressRegularRandom(player, true, returningFromPajamas);
        }
    }

    public void missedNight(ServerPlayer player) {
        if (!owner.config().isEnabled(player.getUUID())) return;
        String playerKey = player.getUUID().toString();
        state.missedNight.put(playerKey, true);
        if (state.pajamaOutfits.containsKey(playerKey)) {
            state.save(statePath, DailyDress.LOGGER);
            return;
        }
        List<Path> choices = findSkins(player, "all");
        choices.removeIf(path -> !hasTag(path, "pajamas") || isFlaggedVersion(player, path));
        if (!choices.isEmpty()) {
            Path chosen = choices.get(ThreadLocalRandom.current().nextInt(choices.size()));
            apply(player, chosen, false, HistoryUpdate.pajamas());
        } else {
            state.save(statePath, DailyDress.LOGGER);
        }
    }

    public boolean isInPajamas(ServerPlayer player) {
        return state.pajamaOutfits.containsKey(player.getUUID().toString());
    }

    public void dressNow(ServerPlayer player, boolean afterSleep) {
        if (isInPajamas(player)) {
            player.sendSystemMessage(styled("You're in pajamas until you sleep.", ChatFormatting.GRAY));
            return;
        }
        dressRegularRandom(player, afterSleep);
    }

    public void dressNext(ServerPlayer player) {
        if (isInPajamas(player)) {
            player.sendSystemMessage(styled("You’re in pajamas until you sleep.", ChatFormatting.GRAY));
            return;
        }
        if (!dressFromHistory(player, true)) {
            dressRegularRandom(player, false);
        }
    }

    public boolean dressPrevious(ServerPlayer player) {
        if (isInPajamas(player)) {
            player.sendSystemMessage(styled("You’re in pajamas until you sleep.", ChatFormatting.GRAY));
            return false;
        }
        if (dressFromHistory(player, false)) return true;
        player.sendSystemMessage(styled(
                "No previous Daily Dress outfit is still available.",
                ChatFormatting.GRAY
        ));
        return false;
    }

    public Set<String> wearableNames(ServerPlayer player) {
        return isInPajamas(player) ? Set.of() : wearableOutfits(player).keySet();
    }

    public boolean wear(ServerPlayer player, String name) {
        if (isInPajamas(player)) {
            player.sendSystemMessage(styled("You’re in pajamas until you sleep.", ChatFormatting.GRAY));
            return false;
        }
        Path chosen = wearableOutfits(player).entrySet().stream()
                .filter(entry -> entry.getKey().equalsIgnoreCase(name.strip()))
                .map(Map.Entry::getValue)
                .findFirst().orElse(null);
        if (chosen == null) {
            player.sendSystemMessage(styled(
                    "No approved outfit matches that name. Press Tab to see your synced looks.",
                    ChatFormatting.RED));
            return false;
        }
        apply(player, chosen, false, HistoryUpdate.record());
        return true;
    }

    private Map<String, Path> wearableOutfits(ServerPlayer player) {
        var outfits = new java.util.TreeMap<String, Path>(String.CASE_INSENSITIVE_ORDER);
        List<Path> choices = regularSkins(player, "all");
        choices.sort(java.util.Comparator.comparing(this::outfitId));
        for (Path path : choices) {
            if (isFlaggedVersion(player, path)) continue;
            String label = displayName(path).strip();
            if (label.isEmpty()) label = path.getFileName().toString();
            String name = label;
            for (int number = 2; outfits.containsKey(name); number++) {
                name = label + " (" + number + ")";
            }
            outfits.put(name, path);
        }
        return outfits;
    }

    private void dressRegularRandom(ServerPlayer player, boolean afterSleep) {
        dressRegularRandom(player, afterSleep, false);
    }

    private void dressRegularRandom(ServerPlayer player, boolean afterSleep, boolean returningFromPajamas) {
        List<Path> choices = regularSkins(player, activeBatch(player));
        if (choices.isEmpty()) {
            String batch = activeBatch(player);
            String detail = batch.equals("all")
                    ? "any approved looks in your wardrobe"
                    : "any outfits in your active “" + batch + "” rotation; use /dailydress rotation all to reset it";
            player.sendSystemMessage(styled("Daily Dress could not find " + detail + ".", ChatFormatting.RED));
            if (returningFromPajamas) clearPajamas(player);
            return;
        }

        choices.removeIf(path -> isFlaggedVersion(player, path));
        if (choices.isEmpty()) {
            player.sendSystemMessage(styled(
                    "Daily Dress found outfits, but every current version is flagged. Regenerate one or clear its flag from the report.",
                    ChatFormatting.RED
            ));
            if (returningFromPajamas) clearPajamas(player);
            return;
        }

        String current = returningFromPajamas
                ? state.pajamaOutfits.get(player.getUUID().toString())
                : currentOutfit(player);
        if (current != null) {
            choices.removeIf(path -> outfitId(path).equals(current));
        }
        if (choices.isEmpty()) {
            player.sendSystemMessage(styled(
                    "Daily Dress could not find a different eligible outfit.",
                    ChatFormatting.GRAY
            ));
            if (returningFromPajamas) clearPajamas(player);
            return;
        }

        Path chosen = choices.get(ThreadLocalRandom.current().nextInt(choices.size()));
        if (returningFromPajamas) clearPajamas(player);
        apply(player, chosen, afterSleep, HistoryUpdate.record());
    }

    private void clearPajamas(ServerPlayer player) {
        String playerKey = player.getUUID().toString();
        state.pajamaOutfits.remove(playerKey);
        state.missedNight.remove(playerKey);
        state.save(statePath, DailyDress.LOGGER);
    }

    private boolean hasTag(Path path, String tag) {
        SkinMetadata metadata = metadataFor(path);
        return metadata != null && metadata.tags != null && metadata.tags.stream()
                .filter(java.util.Objects::nonNull).anyMatch(value -> value.equalsIgnoreCase(tag));
    }

    private boolean dressFromHistory(ServerPlayer player, boolean forward) {
        List<Path> choices = findSkins(player, "all");
        choices.removeIf(path -> hasTag(path, "pajamas") || isFlaggedVersion(player, path));

        Map<String, Path> pathsById = new java.util.LinkedHashMap<>();
        choices.forEach(path -> pathsById.put(outfitId(path), path));
        String current = currentOutfit(player);
        if (current != null) pathsById.remove(current);

        OutfitHistory history = state.outfitHistory(player.getUUID().toString());
        Optional<OutfitHistory.Selection> selection = forward
                ? history.nextAvailable(pathsById.keySet())
                : history.previousAvailable(pathsById.keySet());
        if (selection.isEmpty()) return false;

        Path chosen = pathsById.get(selection.get().outfitId());
        if (chosen == null) return false;
        HistoryUpdate update = forward
                ? HistoryUpdate.forward(selection.get())
                : HistoryUpdate.previous(selection.get());
        apply(player, chosen, false, update);
        return true;
    }

    public Optional<String> flagCurrentAndDressNext(ServerPlayer player, String note) {
        String playerKey = player.getUUID().toString();
        String currentId = currentOutfit(player);
        if (currentId == null || currentId.isBlank()) return Optional.empty();

        Optional<Path> currentPath = findSkins(player, "all").stream()
                .filter(path -> outfitId(path).equals(currentId))
                .findFirst();
        if (currentPath.isEmpty()) return Optional.empty();

        Path path = currentPath.get();
        final String contentHash;
        try {
            contentHash = sha256(path);
        } catch (IOException exception) {
            DailyDress.LOGGER.error("Could not hash flagged outfit {}", path, exception);
            return Optional.empty();
        }

        String cleanedNote = note == null ? "" : note.strip();
        if (cleanedNote.length() > 240) cleanedNote = cleanedNote.substring(0, 240);
        DailyDressState.FlaggedOutfit flagged = new DailyDressState.FlaggedOutfit(
                currentId,
                contentHash,
                path.getFileName().toString(),
                player.getGameProfile().name(),
                Instant.now().toString(),
                cleanedNote
        );
        synchronized (state) {
            state.flaggedOutfits.computeIfAbsent(playerKey, ignored -> new java.util.LinkedHashMap<>())
                    .put(currentId, flagged);
        }
        state.save(statePath, DailyDress.LOGGER);
        state.saveFlagReport(flagReportPath, DailyDress.LOGGER);
        String name = displayName(path);
        DailyDress.LOGGER.info("{} flagged Daily Dress outfit {} ({})", player.getGameProfile().name(), currentId, cleanedNote);
        if (!isInPajamas(player)) dressRegularRandom(player, false);
        return Optional.of(name);
    }

    public int flaggedCount(ServerPlayer player) {
        Map<String, DailyDressState.FlaggedOutfit> flags = state.flaggedOutfits.get(player.getUUID().toString());
        return flags == null ? 0 : flags.size();
    }

    public Path flagReportPath() {
        return flagReportPath;
    }

    public int countSkins(ServerPlayer player) {
        return regularSkins(player, activeBatch(player)).size();
    }

    public int countAllSkins(ServerPlayer player) {
        return findSkins(player, "all").size();
    }

    public String activeBatch(ServerPlayer player) {
        return state.activeBatches.getOrDefault(player.getUUID().toString(), "all");
    }

    public List<String> rotationSuggestions(ServerPlayer player, String input) {
        String query = input.toLowerCase(Locale.ROOT);
        int separator = query.lastIndexOf('+');
        String prefix = query.substring(0, separator + 1);
        List<String> selected = Arrays.asList(prefix.split("\\+"));
        Set<String> categories = new java.util.TreeSet<>();
        if (prefix.isEmpty()) categories.add("all");
        for (Path skin : regularSkins(player, prefix)) {
            SkinMetadata metadata = metadataFor(skin);
            if (metadata == null) continue;
            if (metadata.favorite) categories.add("favorites");
            if (metadata.tags != null) {
                for (String tag : metadata.tags) {
                    if (tag != null && tag.matches("[a-z0-9_-]+") && !tag.equals("pajamas")) {
                        categories.add(tag);
                    }
                }
            }
        }
        return categories.stream()
                .filter(category -> !selected.contains(category))
                .map(category -> prefix + category)
                .filter(suggestion -> suggestion.startsWith(query))
                .limit(100)
                .toList();
    }

    public int setBatch(ServerPlayer player, String requested) {
        String batch = normalizeBatch(requested);
        int count = regularSkins(player, batch).size();
        if (count == 0 && !batch.equals("all")) return -1;
        state.activeBatches.put(player.getUUID().toString(), batch);
        state.save(statePath, DailyDress.LOGGER);
        return count;
    }

    public Path sharedWardrobe() {
        return resolveInsideRoot(owner.config().sharedWardrobe);
    }

    public Path personalWardrobes() {
        return resolveInsideRoot(owner.config().personalWardrobes);
    }

    public Path personalWardrobe(ServerPlayer player) {
        return personalWardrobe(player.getUUID());
    }

    public Path personalWardrobe(java.util.UUID playerId) {
        return personalWardrobes().resolve(playerId.toString());
    }

    public Path root() {
        return root;
    }

    private List<Path> regularSkins(ServerPlayer player, String batch) {
        List<Path> skins = findSkins(player, batch);
        skins.removeIf(path -> hasTag(path, "pajamas"));
        return skins;
    }

    private List<Path> findSkins(ServerPlayer player, String batch) {
        List<Path> skins = new ArrayList<>();
        if (owner.config().includeSharedWardrobe) {
            collectValidSkins(sharedWardrobe(), skins, batch);
        }
        Path personal = personalWardrobe(player);
        try {
            Files.createDirectories(personal);
        } catch (IOException exception) {
            DailyDress.LOGGER.warn("Could not create personal wardrobe {}", personal, exception);
        }
        collectValidSkins(personal, skins, batch);
        return skins;
    }

    private boolean isFlaggedVersion(ServerPlayer player, Path path) {
        Map<String, DailyDressState.FlaggedOutfit> flags = state.flaggedOutfits.get(player.getUUID().toString());
        if (flags == null) return false;
        DailyDressState.FlaggedOutfit flagged = flags.get(outfitId(path));
        if (flagged == null || flagged.contentSha256() == null) return false;
        try {
            return flagged.contentSha256().equals(sha256(path));
        } catch (IOException exception) {
            DailyDress.LOGGER.warn("Could not compare flagged outfit version {}", path, exception);
            return true;
        }
    }

    private void collectValidSkins(Path directory, List<Path> destination, String batch) {
        if (!Files.isDirectory(directory)) return;
        WardrobeMetadata metadata = loadMetadata(directory);
        try (Stream<Path> files = Files.walk(directory)) {
            files.filter(Files::isRegularFile)
                    .filter(path -> path.getFileName().toString().toLowerCase(Locale.ROOT).endsWith(".png"))
                    .filter(this::isValidSkin)
                    .filter(path -> {
                        String relative = directory.relativize(path).toString().replace('\\', '/');
                        return matchesBatch(metadata, relative, batch)
                                && isApprovedVersion(metadata.skins == null ? null : metadata.skins.get(relative), path);
                    })
                    .forEach(destination::add);
        } catch (IOException exception) {
            DailyDress.LOGGER.warn("Could not scan wardrobe {}", directory, exception);
        }
    }

    private static boolean isApprovedVersion(SkinMetadata skin, Path path) {
        if (skin == null || skin.approvedVersion == null
                || !("slim".equals(skin.model) || "classic".equals(skin.model))) return false;
        try {
            return skin.approvedVersion.equals(skin.model + ":" + sha256(path));
        } catch (IOException exception) {
            DailyDress.LOGGER.warn("Could not verify approval for {}", path, exception);
            return false;
        }
    }

    private boolean isValidSkin(Path path) {
        try {
            BufferedImage image = ImageIO.read(path.toFile());
            return image != null && image.getWidth() == 64 && image.getHeight() == 64;
        } catch (IOException exception) {
            return false;
        }
    }

    private static String normalizeBatch(String requested) {
        if (requested == null || requested.isBlank()) return "all";
        String normalized = requested.strip().toLowerCase(Locale.ROOT)
                .replace(',', '+')
                .replace('&', '+')
                .replace(" ", "");
        normalized = Arrays.stream(normalized.split("\\+"))
                .map(part -> part.equals("favorite") ? "favorites" : part)
                .reduce((left, right) -> left + "+" + right)
                .orElse("all");
        if (normalized.equals("kept")) return "all";
        if (!normalized.matches("[a-z0-9_-]+(?:\\+[a-z0-9_-]+)*")) return "all";
        return normalized;
    }

    private static boolean matchesBatch(WardrobeMetadata metadata, String relative, String batch) {
        SkinMetadata skin = metadata.skins == null ? null : metadata.skins.get(relative);
        if (skin != null && "remove".equalsIgnoreCase(skin.status)) return false;
        String normalized = normalizeBatch(batch);
        if (normalized.equals("all")) return true;
        if (skin == null) return false;
        Set<String> requested = new HashSet<>(Arrays.asList(normalized.split("\\+")));
        if (requested.remove("favorites") && !skin.favorite) return false;
        if (requested.isEmpty()) return true;
        Set<String> tags = new HashSet<>();
        if (skin.tags != null) {
            skin.tags.stream().filter(java.util.Objects::nonNull)
                    .map(value -> value.toLowerCase(Locale.ROOT)).forEach(tags::add);
        }
        return requested.stream().allMatch(tags::contains);
    }

    private WardrobeMetadata loadMetadata(Path directory) {
        Path path = directory.resolve(METADATA_FILE);
        if (!Files.isRegularFile(path)) return new WardrobeMetadata();
        try (var reader = Files.newBufferedReader(path)) {
            WardrobeMetadata metadata = GSON.fromJson(reader, WardrobeMetadata.class);
            return metadata == null ? new WardrobeMetadata() : metadata;
        } catch (Exception exception) {
            DailyDress.LOGGER.warn("Could not read wardrobe metadata {}", path, exception);
            return new WardrobeMetadata();
        }
    }

    private SkinMetadata metadataFor(Path skinPath) {
        Path current = skinPath.getParent();
        Path normalizedRoot = root.toAbsolutePath().normalize();
        while (current != null && current.toAbsolutePath().normalize().startsWith(normalizedRoot)) {
            Path manifest = current.resolve(METADATA_FILE);
            if (Files.isRegularFile(manifest)) {
                WardrobeMetadata metadata = loadMetadata(current);
                String relative = current.relativize(skinPath).toString().replace('\\', '/');
                return metadata.skins == null ? null : metadata.skins.get(relative);
            }
            current = current.getParent();
        }
        return null;
    }

    private void apply(ServerPlayer player, Path chosen, boolean afterSleep, HistoryUpdate historyUpdate) {
        if (!FabricLoader.getInstance().isModLoaded("skinrestorer")) {
            player.sendSystemMessage(styled("Install Skin Restorer on this server to wear Daily Dress outfits.", ChatFormatting.RED));
            return;
        }
        var metadata = metadataFor(chosen);
        if (metadata == null || metadata.approvedVersion == null) return;
        var variant = "slim".equals(metadata.model) ? SkinVariant.SLIM : SkinVariant.CLASSIC;
        final byte[] png;
        final String cacheKey;
        try {
            png = Files.readAllBytes(chosen);
            cacheKey = metadata.model + ":" + sha256(png);
            if (!cacheKey.equals(metadata.approvedVersion)) return;
        } catch (IOException exception) {
            player.sendSystemMessage(styled("Daily Dress could not read " + chosen.getFileName() + ".", ChatFormatting.RED));
            return;
        }

        DailyDressState.CachedSkin cached = state.skinCache.get(cacheKey);
        if (cached != null) {
            setSkin(player, chosen, new Property("textures", cached.value(), cached.signature()), variant, afterSleep, historyUpdate);
            return;
        }

        if (owner.config().announceOutfit) {
            player.sendSystemMessage(styled("Daily Dress is preparing “" + displayName(chosen) + "”…", ChatFormatting.LIGHT_PURPLE));
        }
        CompletableFuture<Optional<Property>> future = pendingUploads.computeIfAbsent(cacheKey, ignored ->
                CompletableFuture.supplyAsync(
                        () -> {
                            try {
                                Path snapshot = Files.createTempFile("daily-dress-approved-", ".png");
                                try {
                                    Files.write(snapshot, png);
                                    return MineskinService.INSTANCE.signSkin(snapshot.toUri(), variant);
                                } finally {
                                    Files.deleteIfExists(snapshot);
                                }
                            } catch (Exception exception) {
                                throw new java.util.concurrent.CompletionException(exception);
                            }
                        },
                        uploader
                )
        );

        MinecraftServer server = player.level().getServer();
        future.whenComplete((skin, error) -> {
            pendingUploads.remove(cacheKey, future);
            server.execute(() -> {
                ServerPlayer current = server.getPlayerList().getPlayer(player.getUUID());
                if (current == null) return;
                if (historyUpdate.action() == HistoryAction.PAJAMAS
                        && (!state.missedNight.containsKey(current.getUUID().toString()) || isInPajamas(current))) return;
                if (error != null || skin == null || skin.isEmpty()) {
                    DailyDress.LOGGER.error("Could not upload skin {}", chosen, error);
                    current.sendSystemMessage(styled("Daily Dress could not prepare that outfit. MineSkin may be busy; try /dailydress next in a moment.", ChatFormatting.RED));
                    return;
                }

                var currentMetadata = metadataFor(chosen);
                if (currentMetadata == null || "remove".equalsIgnoreCase(currentMetadata.status)
                        || !cacheKey.equals(currentMetadata.approvedVersion) || !isApprovedVersion(currentMetadata, chosen)) {
                    current.sendSystemMessage(styled("That outfit changed during preparation. Try the rotation again.", ChatFormatting.GRAY));
                    return;
                }
                Property property = skin.get();
                state.skinCache.put(cacheKey, new DailyDressState.CachedSkin(property.value(), property.signature()));
                setSkin(current, chosen, property, variant, afterSleep, historyUpdate);
            });
        });
    }

    private void setSkin(
            ServerPlayer player,
            Path chosen,
            Property property,
            SkinVariant variant,
            boolean afterSleep,
            HistoryUpdate historyUpdate
    ) {
        try {
            OutfitSkinRefresh.apply(player, new SkinValue("daily_dress", outfitId(chosen), variant, property));
            String playerKey = player.getUUID().toString();
            String chosenId = outfitId(chosen);
            if (historyUpdate.action() == HistoryAction.PAJAMAS) {
                state.pajamaOutfits.put(playerKey, chosenId);
                state.missedNight.put(playerKey, true);
            } else {
                OutfitHistory history = state.outfitHistory(playerKey);
                if (historyUpdate.action() == HistoryAction.RECORD || !history.activate(historyUpdate.selection())) {
                    history.record(chosenId);
                }
            }
            state.lastOutfit.put(playerKey, chosenId);
            state.save(statePath, DailyDress.LOGGER);
            if (historyUpdate.action() == HistoryAction.PREVIOUS) {
                player.sendSystemMessage(styled(
                        "Changed back to your previous outfit, “" + displayName(chosen) + "” ✿",
                        ChatFormatting.LIGHT_PURPLE
                ));
            } else if (owner.config().announceOutfit) {
                String lead = afterSleep ? "Good morning! Today’s outfit is " : "Changed into ";
                player.sendSystemMessage(styled(lead + "“" + displayName(chosen) + "” ✿", ChatFormatting.LIGHT_PURPLE));
            }
        } catch (RuntimeException exception) {
            DailyDress.LOGGER.error("Could not apply skin {} to {}", chosen, player.getGameProfile().name(), exception);
            player.sendSystemMessage(styled("Daily Dress prepared the outfit but could not put it on.", ChatFormatting.RED));
        }
    }

    private Path resolveInsideRoot(String configured) {
        Path resolved = root.resolve(configured).normalize();
        return resolved.startsWith(root) ? resolved : root.resolve("wardrobe/shared");
    }

    private String outfitId(Path path) {
        try {
            return root.relativize(path.toAbsolutePath().normalize()).toString().replace('\\', '/');
        } catch (IllegalArgumentException exception) {
            return path.toAbsolutePath().normalize().toString();
        }
    }

    private String currentOutfit(ServerPlayer player) {
        String playerKey = player.getUUID().toString();
        String pajamas = state.pajamaOutfits.get(playerKey);
        return pajamas != null ? pajamas : state.outfitHistory(playerKey).current().orElse(state.lastOutfit.get(playerKey));
    }

    private static String displayName(Path path) {
        String name = path.getFileName().toString();
        int dot = name.lastIndexOf('.');
        if (dot > 0) name = name.substring(0, dot);
        return name.replace('_', ' ').replace('-', ' ');
    }

    private static String sha256(Path path) throws IOException {
        MessageDigest digest = sha256Digest();
        try (InputStream input = Files.newInputStream(path)) {
            byte[] buffer = new byte[8192];
            int read;
            while ((read = input.read(buffer)) >= 0) {
                digest.update(buffer, 0, read);
            }
        }
        return HexFormat.of().formatHex(digest.digest());
    }

    private static String sha256(byte[] png) {
        return HexFormat.of().formatHex(sha256Digest().digest(png));
    }

    private static MessageDigest sha256Digest() {
        try {
            return MessageDigest.getInstance("SHA-256");
        } catch (NoSuchAlgorithmException impossible) {
            throw new IllegalStateException(impossible);
        }
    }

    private static Component styled(String text, ChatFormatting color) {
        return Component.literal(text).withStyle(color);
    }

    private static final class WardrobeMetadata {
        Map<String, SkinMetadata> skins = Collections.emptyMap();
    }

    private static final class SkinMetadata {
        String approvedVersion;
        boolean favorite;
        String status = "unsorted";
        List<String> tags = Collections.emptyList();
        String model = "auto";
    }

    private enum HistoryAction {
        RECORD,
        PREVIOUS,
        FORWARD,
        PAJAMAS
    }

    private record HistoryUpdate(HistoryAction action, OutfitHistory.Selection selection) {
        private static HistoryUpdate record() {
            return new HistoryUpdate(HistoryAction.RECORD, null);
        }

        private static HistoryUpdate previous(OutfitHistory.Selection selection) {
            return new HistoryUpdate(HistoryAction.PREVIOUS, selection);
        }

        private static HistoryUpdate forward(OutfitHistory.Selection selection) {
            return new HistoryUpdate(HistoryAction.FORWARD, selection);
        }

        private static HistoryUpdate pajamas() {
            return new HistoryUpdate(HistoryAction.PAJAMAS, null);
        }

    }

    @Override
    public void close() {
        uploader.shutdown();
        state.save(statePath, DailyDress.LOGGER);
    }
}
