import 'dart:async';
import 'dart:io';

// Keep compatibility with Flutter releases that ship Material in the SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:nsd/nsd.dart';

import 'server.dart';

const _serverType = '_ultrastar._tcp';
const _searchTime = Duration(seconds: 10);

Future<Service> _resolveServer(Service service) async {
  try {
    return await resolve(service).timeout(_searchTime);
  } catch (_) {
    // The advertisement may have disappeared since it was shown in the list.
    throw const ServerError(
      'No se pudo localizar ese servidor en la red local.',
    );
  }
}

Future<List<InternetAddress>> _resolvedAddresses(
  Service service,
  String? host,
) async {
  final addresses = service.addresses ?? const <InternetAddress>[];
  if (addresses.isNotEmpty ||
      host == null ||
      InternetAddress.tryParse(host) != null) {
    return addresses;
  }
  try {
    return await InternetAddress.lookup(
      host,
    ).timeout(const Duration(seconds: 2));
  } on SocketException {
    return addresses;
  } on TimeoutException {
    return addresses;
  }
}

Future<UltraStarServer> connectDiscoveredServer(Service service) async {
  final resolved = await _resolveServer(service);
  final port = resolved.port;
  if (port != null && port > 0 && port <= 65535) {
    final host = resolved.host?.replaceFirst(RegExp(r'\.$'), '');
    final addresses = await _resolvedAddresses(resolved, host);
    final hosts = <String>{
      if (host != null &&
          resolved.addresses?.isNotEmpty != true &&
          addresses.length <= 1)
        host,
      for (final address in addresses)
        if (!address.isLinkLocal) address.address,
      ?host,
      for (final address in addresses) address.address,
    };
    ServerError? lastError;
    for (final target in hosts) {
      if (target.isEmpty) continue;
      final candidate = UltraStarServer(
        Uri(scheme: 'http', host: target, port: port),
      );
      try {
        await candidate.verifyDiscoveredServer();
        return candidate;
      } on ServerError catch (error) {
        candidate.close();
        lastError = error;
      }
    }
    if (lastError != null) throw lastError;
  }
  throw const ServerError('No se pudo localizar ese servidor en la red local.');
}

Future<List<Uri>> discoveredOwnerAddresses(Service service) async {
  final resolved = await _resolveServer(service);
  final port = resolved.port;
  if (port == null || port <= 0 || port > 65535) return [];
  final host = resolved.host?.replaceFirst(RegExp(r'\.$'), '');
  final addresses = await _resolvedAddresses(resolved, host);
  return [
    for (final address in addresses)
      if (address.type == InternetAddressType.IPv4)
        Uri(scheme: 'https', host: address.address, port: port),
    if (host != null) Uri(scheme: 'https', host: host, port: port),
  ];
}

class ServerDiscovery extends StatefulWidget {
  const ServerDiscovery({
    super.key,
    required this.onSelected,
    required this.enabled,
    this.owner = false,
  });

  final ValueChanged<Service> onSelected;
  final bool enabled;
  final bool owner;

  @override
  State<ServerDiscovery> createState() => _ServerDiscoveryState();
}

class _ServerDiscoveryState extends State<ServerDiscovery> {
  Discovery? _discovery;
  Timer? _timer;
  List<Service> _services = [];
  bool _searching = false;
  bool _unavailable = false;

  @override
  void initState() {
    super.initState();
    unawaited(_search());
  }

  Future<void> _search() async {
    setState(() {
      _services = [];
      _searching = true;
      _unavailable = false;
    });
    final pending = startDiscovery(
      widget.owner ? '_usce-owner._tcp' : _serverType,
      autoResolve: false,
    );
    try {
      final discovery = await pending.timeout(_searchTime);
      if (!mounted) {
        await _stop(discovery);
        return;
      }
      _discovery = discovery;
      discovery.addListener(_updateServices);
      _updateServices();
      _timer = Timer(_searchTime, () async {
        await _stop(discovery);
        if (mounted) setState(() => _searching = false);
      });
    } catch (error) {
      if (error is TimeoutException) {
        unawaited(pending.then(_stop, onError: (Object _) {}));
      }
      if (mounted) {
        setState(() {
          _searching = false;
          _unavailable = true;
        });
      }
    }
  }

  void _updateServices() {
    final services = _discovery!.services.toList();
    services.sort((a, b) => (a.name ?? '').compareTo(b.name ?? ''));
    setState(() => _services = services);
  }

  Future<void> _stop(Discovery discovery) async {
    discovery.removeListener(_updateServices);
    if (identical(_discovery, discovery)) _discovery = null;
    try {
      await stopDiscovery(discovery).timeout(const Duration(seconds: 3));
    } catch (_) {
      // The platform may already have stopped browsing the network.
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (_discovery case final discovery?) unawaited(_stop(discovery));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(
          widget.owner
              ? 'UltraStar on this network'
              : 'Servidores en la red local',
        ),
        trailing: IconButton(
          onPressed: widget.enabled && !_searching ? _search : null,
          tooltip: widget.owner ? 'Search again' : 'Buscar servidores de nuevo',
          icon: const Icon(Icons.refresh),
        ),
      ),
      if (_searching) const LinearProgressIndicator(),
      if (_services.isEmpty)
        Text(
          widget.owner
              ? (_searching
                    ? 'Searching…'
                    : 'No owner remotes found on this network.')
              : _searching
              ? 'Buscando servidores…'
              : _unavailable
              ? 'No se pudo buscar. Comprueba el permiso de red local.'
              : 'No se encontraron servidores. Comprueba que el servidor esté encendido y en la misma red.',
        ),
      for (final service in _services)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.dns_outlined),
          title: Text(
            service.name ??
                (widget.owner
                    ? 'UltraStar Owner Remote'
                    : 'UltraStar Songs Finder'),
          ),
          trailing: const Icon(Icons.chevron_right),
          enabled: widget.enabled,
          onTap: widget.enabled ? () => widget.onSelected(service) : null,
        ),
    ],
  );
}
