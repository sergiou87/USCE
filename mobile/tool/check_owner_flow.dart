import 'dart:io';

import 'package:ultrastar_finder/owner_api.dart';

Future<void> main(List<String> args) async {
  final windowsGame = args.length == 2 && args.first == '--windows-game';
  final playingFlow = windowsGame || (args.length == 2 && args.first == '--game');
  final invitation = OwnerInvitation.parse(playingFlow ? args.last : args.single);
  final incorrect = OwnerApi(invitation.address, '0' * 64);
  try {
    await incorrect.claim(invitation.code);
    throw StateError('Accepted a different certificate fingerprint');
  } on HandshakeException {
    // The server never receives the pairing code on a rejected connection.
  } finally {
    incorrect.close();
  }

  final api = OwnerApi(invitation.address, invitation.fingerprint);
  try {
    final claim = await api.claim(invitation.code);
    if (await api.completePairing(claim)) {
      throw StateError('Paired before the game confirmed');
    }
    stdout.writeln('ready to confirm');
    await stdout.flush();
    if (stdin.readLineSync() != 'confirmed') {
      throw StateError('Could not finish pairing');
    }
    final confirmDeadline = Stopwatch()..start();
    while (!await api.completePairing(claim)) {
      if (confirmDeadline.elapsed > const Duration(seconds: 3)) {
        throw StateError('The game did not confirm pairing');
      }
      await Future<void>.delayed(const Duration(milliseconds: 60));
    }
    final request = (await api.requests()).single;
    await api.approve(request.id);
    if (!(await api.requests()).single.approved) {
      throw StateError('Request was not approved');
    }
    stdout.writeln('ready to start');
    await stdout.flush();
    await api.start(request.id);
    if ((await api.requests()).isNotEmpty) {
      throw StateError('The started song is still in the queue');
    }
    if (playingFlow) {
      stdout.writeln('waiting for player setup');
      await stdout.flush();
      final setup = stdin.readLineSync();
      if (setup != 'continue') {
        throw StateError('Player setup was not observed');
      }
      if (windowsGame) await api.control('menu.left');
      await api.control('menu.select');
      stdout.writeln('waiting for song completion');
      await stdout.flush();
      final result = stdin.readLineSync();
      if (result == 'results') {
        await api.control('menu.select');
        stdout.writeln('results continued');
        await stdout.flush();
        final next = stdin.readLineSync();
        if (next == 'high scores') {
          await api.control('menu.select');
        } else if (next != 'song selection') {
          throw StateError('Unexpected screen after results');
        }
      } else if (result != 'song selection') {
        throw StateError('Song did not finish');
      }
    }
    stdout.writeln(
      'Dart owner client: pinned TLS, pairing, approval and start passed',
    );
  } finally {
    api.close();
  }
}
