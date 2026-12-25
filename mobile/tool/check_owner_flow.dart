import 'dart:io';

import 'package:ultrastar_finder/owner_api.dart';

Future<void> main(List<String> args) async {
  final invitation = OwnerInvitation.parse(args.single);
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
    if (stdin.readLineSync() != 'confirmed' ||
        !await api.completePairing(claim)) {
      throw StateError('Could not finish pairing');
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
    stdout.writeln(
      'Dart owner client: pinned TLS, pairing, approval and start passed',
    );
  } finally {
    api.close();
  }
}
