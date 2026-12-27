package dev.roses.dailydress;

import com.mojang.brigadier.CommandDispatcher;
import com.mojang.brigadier.builder.LiteralArgumentBuilder;
import net.minecraft.commands.arguments.StringArgument;
import com.mojang.brigadier.exceptions.CommandSyntaxException;
import net.fabricmc.fabric.api.command.v2.CommandRegistrationCallback;
import net.fabricmc.fabric.api.networking.v1.ServerPlayNetworking;
import net.minecraft.ChatFormatting;
import net.minecraft.commands.CommandSourceStack;
import net.minecraft.commands.Commands;
import net.minecraft.commands.suggestions.SuggestionProviders;
import net.minecraft.network.chat.Component;
import net.minecraft.server.level.ServerPlayer;

import java.util.Locale;
import java.util.Optional;

public final class DailyDressCommands {
    private final DailyDress owner;
    private final WardrobeService wardrobe;

    public DailyDressCommands(DailyDress owner, WardrobeService wardrobe) {
        this.owner = owner;
        this.wardrobe = wardrobe;
    }

    public void register() {
        CommandRegistrationCallback.EVENT.register((dispatcher, registryAccess, environment) -> register(dispatcher));
    }

    private void register(CommandDispatcher<CommandSourceStack> dispatcher) {
        dispatcher.register(Commands.literal("dailydress")
                .executes(context -> status(context.getSource()))
                .then(Commands.literal("on").executes(context -> setEnabled(context.getSource(), true)))
                .then(Commands.literal("off").executes(context -> setEnabled(context.getSource(), false)))
                .then(Commands.literal("next").executes(context -> next(context.getSource())))
                .then(Commands.literal("previous").executes(context -> previous(context.getSource())))
                .then(Commands.literal("wear")
                        .then(Commands.argument("skin", StringArgument.greedyString())
                                .suggests(SuggestionProviders.serverOnly((server, context, builder) -> {
                                    if (context.getSource().entity() instanceof ServerPlayer player) {
                                        String query = builder.getRemaining().toLowerCase(Locale.ROOT);
                                        wardrobe.wearableNames(player).stream()
                                                .filter(name -> name.toLowerCase(Locale.ROOT).contains(query))
                                                .limit(100)
                                                .forEach(builder::suggest);
                                    }
                                    return builder.buildFuture();
                                }))
                                .executes(context -> wardrobe.wear(
                                        context.getSource().getPlayerOrException(),
                                        StringArgument.getString(context, "skin")
                                ) ? 1 : 0)))
                .then(rotationCommand("rotation"))
                .then(rotationCommand("batch"))
                .then(Commands.literal("help").executes(context -> help(context.getSource())))
                .then(Commands.literal("flag")
                        .executes(context -> flag(context.getSource(), ""))
                        .then(Commands.argument("note", StringArgument.greedyString())
                                .executes(context -> flag(
                                        context.getSource(),
                                        StringArgument.getString(context, "note")
                                )))
                )
                .then(Commands.literal("flags").executes(context -> flags(context.getSource())))
                .then(Commands.literal("status").executes(context -> status(context.getSource())))
                .then(Commands.literal("reload").executes(context -> reload(context.getSource())))
        );
    }

    private LiteralArgumentBuilder<CommandSourceStack> rotationCommand(String name) {
        return Commands.literal(name)
                .executes(context -> rotationStatus(context.getSource()))
                .then(Commands.argument("category", StringArgument.word())
                        .suggests(SuggestionProviders.serverOnly((server, context, builder) -> {
                            if (context.getSource().entity() instanceof ServerPlayer player) {
                                wardrobe.rotationSuggestions(player, builder.getRemaining()).forEach(builder::suggest);
                            }
                            return builder.buildFuture();
                        }))
                        .executes(context -> setRotation(
                                context.getSource(), StringArgument.getString(context, "category"))));
    }

    private int help(CommandSourceStack source) throws CommandSyntaxException {
        ServerPlayer player = source.getPlayerOrException();
        player.sendSystemMessage(message("""
                Daily Dress commands
                on / off — enable or pause outfit changes
                status — see your current rotation and outfit count
                wear <outfit> — pick a look now, with Tab suggestions
                next / previous — browse your outfit history
                rotation [category] — see or choose what can rotate after sleep
                flag [note] — skip this version and choose another outfit
                flags — see how many outfits are flagged
                reload — reread Daily Dress settings
                """.strip(), ChatFormatting.LIGHT_PURPLE));
        return 1;
    }

    private int setEnabled(CommandSourceStack source, boolean enabled) throws CommandSyntaxException {
        ServerPlayer player = source.getPlayerOrException();
        owner.config().setEnabled(player.getUUID(), enabled);
        owner.saveConfig();
        if (enabled && ServerPlayNetworking.canSend(player, SyncPackets.SyncNowPayload.TYPE)) {
            ServerPlayNetworking.send(player, SyncPackets.SyncNowPayload.INSTANCE);
        }
        player.sendSystemMessage(message(enabled
                ? "Daily Dress is on. Sleep through the night to wake up in a new outfit ✿"
                : "Daily Dress is off for you.", enabled ? ChatFormatting.LIGHT_PURPLE : ChatFormatting.GRAY));
        return 1;
    }

    private int next(CommandSourceStack source) throws CommandSyntaxException {
        ServerPlayer player = source.getPlayerOrException();
        wardrobe.dressNext(player);
        return 1;
    }

    private int previous(CommandSourceStack source) throws CommandSyntaxException {
        ServerPlayer player = source.getPlayerOrException();
        return wardrobe.dressPrevious(player) ? 1 : 0;
    }

    private int flag(CommandSourceStack source, String note) throws CommandSyntaxException {
        ServerPlayer player = source.getPlayerOrException();
        Optional<String> flagged = wardrobe.flagCurrentAndDressNext(player, note);
        if (flagged.isEmpty()) {
            player.sendSystemMessage(message(
                    "Daily Dress could not identify the current wardrobe file, so nothing was flagged.",
                    ChatFormatting.RED
            ));
            return 0;
        }
        String noteSuffix = note == null || note.isBlank() ? "" : " Note saved: “" + note.strip() + "”.";
        player.sendSystemMessage(message(
                "Flagged “" + flagged.get() + "”; this exact version will not return. Choosing another outfit now." + noteSuffix,
                ChatFormatting.LIGHT_PURPLE
        ));
        return 1;
    }

    private int rotationStatus(CommandSourceStack source) throws CommandSyntaxException {
        ServerPlayer player = source.getPlayerOrException();
        String batch = wardrobe.activeBatch(player);
        int eligible = wardrobe.countSkins(player);
        player.sendSystemMessage(message(
                "Daily Dress sleep rotation: “" + batch + "” (" + eligible + " outfit" + (eligible == 1 ? "" : "s")
                        + "). Try /dailydress rotation <category> with Tab. Use + to combine filters.",
                ChatFormatting.LIGHT_PURPLE
        ));
        return eligible;
    }

    private int setRotation(CommandSourceStack source, String requested) throws CommandSyntaxException {
        ServerPlayer player = source.getPlayerOrException();
        int count = wardrobe.setBatch(player, requested);
        if (count < 0) {
            player.sendSystemMessage(message(
                    "No synced outfits match “" + requested + "”, so your current sleep rotation stays the same.",
                    ChatFormatting.RED
            ));
            return 0;
        }
        player.sendSystemMessage(message(
                "Daily Dress will now choose from “" + wardrobe.activeBatch(player) + "” after sleep (" + count
                        + " outfit" + (count == 1 ? "" : "s") + ").",
                ChatFormatting.LIGHT_PURPLE
        ));
        return Math.max(1, count);
    }

    private int flags(CommandSourceStack source) throws CommandSyntaxException {
        ServerPlayer player = source.getPlayerOrException();
        int count = wardrobe.flaggedCount(player);
        player.sendSystemMessage(message(
                "You have " + count + " flagged Daily Dress outfit" + (count == 1 ? "" : "s")
                        + ". Corrected files with changed pixels become eligible automatically.",
                ChatFormatting.LIGHT_PURPLE
        ));
        return count;
    }

    private int status(CommandSourceStack source) throws CommandSyntaxException {
        ServerPlayer player = source.getPlayerOrException();
        boolean enabled = owner.config().isEnabled(player.getUUID());
        int count = wardrobe.countSkins(player);
        int total = wardrobe.countAllSkins(player);
        player.sendSystemMessage(message(
                "Daily Dress is " + (enabled ? "ON" : "OFF") + " for you; " + count
                        + " eligible of " + total + " valid outfits in rotation “" + wardrobe.activeBatch(player) + "”; "
                        + wardrobe.flaggedCount(player) + " flagged.",
                enabled ? ChatFormatting.LIGHT_PURPLE : ChatFormatting.GRAY
        ));
        return count;
    }

    private int reload(CommandSourceStack source) throws CommandSyntaxException {
        ServerPlayer player = source.getPlayerOrException();
        owner.reloadConfig();
        wardrobe.ensureFolders();
        player.sendSystemMessage(message("Daily Dress reloaded; found " + wardrobe.countSkins(player) + " outfits.", ChatFormatting.LIGHT_PURPLE));
        return 1;
    }

    private static Component message(String text, ChatFormatting color) {
        return Component.literal(text).withStyle(color);
    }
}
