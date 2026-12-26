// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'owner_actions.dart';
import 'owner_catalog_account.dart';
import 'owner_downloads.dart';
import 'owner_guests.dart';
import 'owner_session.dart';
import 'room_theme.dart';
import 'room_widgets.dart';

class OwnerSettingsPage extends StatelessWidget {
  const OwnerSettingsPage({
    super.key,
    required this.session,
    required this.legacyFinder,
  });

  final OwnerSession session;
  final WidgetBuilder legacyFinder;

  Future<void> _forget(BuildContext context) async {
    final confirmed = await confirmRoomAction(
      context,
      title: 'Forget this connection?',
      message: 'You will need to pair this phone with UltraStar again.',
      action: 'Forget',
    );
    if (!confirmed || !context.mounted) return;
    Navigator.pop(context);
    await session.forget();
  }

  Widget _group(List<Widget> tiles) => Material(
    color: roomSurface,
    borderRadius: BorderRadius.circular(20),
    clipBehavior: Clip.antiAlias,
    child: Column(children: tiles),
  );

  Widget _tile(
    IconData icon,
    String title, {
    String? hint,
    VoidCallback? onTap,
    bool opens = false,
  }) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
    leading: Icon(icon, color: roomCoral),
    title: Text(title),
    subtitle: hint == null
        ? null
        : Text(hint, style: const TextStyle(color: roomMuted)),
    trailing: opens ? const Icon(Icons.chevron_right_rounded) : null,
    onTap: onTap,
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Settings')),
    body: SafeArea(
      child: RoomColumn(
        child: ListenableBuilder(
          listenable: session,
          builder: (context, _) {
            final api = session.api;
            if (api == null) return const SizedBox.shrink();
            final error = session.connectionError;
            return ListView(
              padding: roomPadding.copyWith(top: 0),
              children: [
                const RoomHeading('Room'),
                _group([
                  _tile(
                    Icons.qr_code_rounded,
                    'Invite players',
                    hint: 'Show the player QR on the UltraStar screen',
                    onTap: session.working
                        ? null
                        : () => invitePlayers(context, session),
                  ),
                  _tile(
                    Icons.people_outline,
                    'Guest permissions',
                    opens: true,
                    onTap: () =>
                        openOwnerPage(context, OwnerGuestsPage(api: api)),
                  ),
                  _tile(
                    Icons.volume_up_outlined,
                    'Music volume',
                    onTap: session.working
                        ? null
                        : () => changeVolume(context, session),
                  ),
                ]),
                const RoomHeading('Songs'),
                _group([
                  _tile(
                    Icons.download_rounded,
                    'Downloads',
                    opens: true,
                    onTap: () => openOwnerPage(
                      context,
                      OwnerDownloadsPage(session: session),
                    ),
                  ),
                  _tile(
                    Icons.person_outline,
                    'UltraStar España account',
                    opens: true,
                    onTap: () => openOwnerPage(
                      context,
                      OwnerCatalogAccountPage(api: api),
                    ),
                  ),
                ]),
                const RoomHeading('Connection'),
                _group([
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 4,
                    ),
                    leading: SizedBox.square(
                      dimension: 24,
                      child: Icon(
                        Icons.circle,
                        size: 12,
                        color: error == null ? roomMint : roomCoral,
                      ),
                    ),
                    title: Text(error ?? 'Connected'),
                    subtitle: Text(
                      api.address.host,
                      style: const TextStyle(color: roomMuted),
                    ),
                  ),
                  _tile(
                    Icons.wifi_find_rounded,
                    'Find this UltraStar again',
                    hint: 'Use this if its address changed',
                    onTap: session.working
                        ? null
                        : () => findUltraStar(context, session),
                  ),
                  _tile(
                    Icons.link_off_rounded,
                    'Forget this connection',
                    onTap: session.working ? null : () => _forget(context),
                  ),
                ]),
                const RoomHeading('Older servers'),
                _group([
                  _tile(
                    Icons.dns_outlined,
                    'Songs Finder',
                    hint: 'Connect to a standalone Songs Finder server',
                    opens: true,
                    onTap: () =>
                        openOwnerPage(context, Builder(builder: legacyFinder)),
                  ),
                ]),
              ],
            );
          },
        ),
      ),
    ),
  );
}
