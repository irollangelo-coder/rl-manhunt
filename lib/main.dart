// RL-MANHUNT 2: partite private con codice, GPS, mappa vera.
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

const rawDb = String.fromEnvironment('DB_URL');
final db = rawDb.trim().replaceAll(RegExp(r'/+$'), '');
const runnerColor = Color(0xFFFF4D5E), survivorColor = Color(0xFFFFC940);
int now() => DateTime.now().millisecondsSinceEpoch;

Future<dynamic> api(String method, String path, [Object? body]) async {
  final req = http.Request(method, Uri.parse('$db/games/$path.json'));
  if (body != null) req.body = jsonEncode(body);
  final res = await http.Response.fromStream(
      await req.send().timeout(const Duration(seconds: 10)));
  if (res.statusCode != 200) throw Exception('Server: ${res.statusCode}');
  return jsonDecode(res.body);
}

void main() => runApp(MaterialApp(
    title: 'RL-MANHUNT',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
        brightness: Brightness.dark,
        colorSchemeSeed: const Color(0xFF6C5CE7)),
    home: const Home()));

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final name = TextEditingController(), code = TextEditingController();
  String error = '';
  bool busy = false;

  Future<void> enter(bool create) async {
    setState(() { busy = true; error = ''; });
    try {
      if (db.isEmpty) throw Exception('Manca il file server.txt');
      if (name.text.trim().isEmpty) throw Exception('Scrivi il tuo nome');
      if (!await Geolocator.isLocationServiceEnabled()) {
        throw Exception('Accendi il GPS');
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        throw Exception('Consenti la posizione nelle impostazioni');
      }
      final rnd = Random.secure();
      const abc = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
      final game = create
          ? List.generate(6, (_) => abc[rnd.nextInt(abc.length)]).join()
          : code.text.trim().toUpperCase();
      final id = 'p${now()}${rnd.nextInt(999)}';
      if (create) {
        await api('PUT', game, {'host': id, 'state': 'lobby'});
      } else {
        if (!RegExp(r'^[A-Z0-9]{6}$').hasMatch(game)) {
          throw Exception('Il codice ha 6 caratteri');
        }
        final g = await api('GET', game);
        if (g == null) throw Exception('Partita non trovata');
        if (g['state'] != 'lobby') throw Exception('Partita già iniziata');
      }
      await api('PATCH', '$game/players/$id', {
        'name': name.text.trim(),
        'runner': false,
        'alive': true,
        'code': 1000 + rnd.nextInt(9000),
      });
      if (!mounted) return;
      await Navigator.push(
          context, MaterialPageRoute(builder: (_) => Game(game, id)));
    } catch (e) {
      error = '$e'.replaceFirst('Exception: ', '');
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(24), children: [
            const SizedBox(height: 32),
            const Icon(Icons.radar, size: 96, color: survivorColor),
            const Text('RL-MANHUNT',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 36, fontWeight: FontWeight.w900)),
            const SizedBox(height: 32),
            TextField(
                controller: name,
                maxLength: 14,
                decoration: const InputDecoration(
                    labelText: 'Il tuo nome', filled: true)),
            FilledButton(
                onPressed: busy ? null : () => enter(true),
                child: const Text('Crea partita privata')),
            const SizedBox(height: 32),
            TextField(
                controller: code,
                maxLength: 6,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(
                    labelText: 'Codice partita', filled: true)),
            OutlinedButton(
                onPressed: busy ? null : () => enter(false),
                child: const Text('Entra con il codice')),
            Text(error, style: const TextStyle(color: runnerColor)),
          ]),
        ),
      );
}

class Game extends StatefulWidget {
  const Game(this.game, this.id, {super.key});
  final String game, id;
  @override
  State<Game> createState() => _GameState();
}

class _GameState extends State<Game> {
  Map g = {};
  LatLng? pos;
  StreamSubscription<Position>? gps;
  late final Timer timer;
  final map = MapController();
  double radius = 800;
  int minutes = 120, pingMin = 3, slot = -1;
  int? outSince;
  bool syncing = false, offline = false;

  Map get players => (g['players'] as Map?) ?? {};
  Map get me => (players[widget.id] as Map?) ?? {};
  bool get playing => g['state'] == 'play';

  @override
  void initState() {
    super.initState();
    final LocationSettings settings =
        defaultTargetPlatform == TargetPlatform.android
            ? AndroidSettings(
                accuracy: LocationAccuracy.high,
                intervalDuration: const Duration(seconds: 3),
                foregroundNotificationConfig:
                    const ForegroundNotificationConfig(
                        notificationTitle: 'RL-MANHUNT',
                        notificationText: 'Posizione condivisa con la partita',
                        enableWakeLock: true))
            : AppleSettings(
                accuracy: LocationAccuracy.high,
                allowBackgroundLocationUpdates: true,
                pauseLocationUpdatesAutomatically: false,
                showBackgroundLocationIndicator: true);
    gps = Geolocator.getPositionStream(locationSettings: settings).listen((p) {
      pos = LatLng(p.latitude, p.longitude);
    });
    timer = Timer.periodic(const Duration(seconds: 3), (_) => sync());
    sync();
  }

  @override
  void dispose() {
    timer.cancel();
    gps?.cancel();
    api('DELETE', '${widget.game}/players/${widget.id}').ignore();
    super.dispose();
  }

  // Cerchio uguale su tutti i telefoni: dipende solo dal codice e dall'orario.
  ({LatLng c, double r, LatLng nc, double nr, int phase, int left, bool over})
      zone() {
    final cfg = g['cfg'] as Map;
    final total = (cfg['minutes'] as int) * 60;
    final len = total ~/ 4;
    final t = (now() - (g['start'] as int)) ~/ 1000;
    final phase = (t ~/ len).clamp(0, 3);
    final rnd = Random(widget.game.codeUnits.fold<int>(7, (a, b) => a * 31 + b));
    var c = LatLng((cfg['lat'] as num).toDouble(), (cfg['lng'] as num).toDouble());
    var r = (cfg['radius'] as num).toDouble();
    var nc = c;
    var nr = r;
    for (var i = 0; i <= phase; i++) {
      c = nc;
      r = nr;
      nr = r * 0.55;
      nc = const Distance()
          .offset(c, rnd.nextDouble() * (r - nr), rnd.nextDouble() * 360);
    }
    final k = ((t - phase * len - len / 2) / (len / 2)).clamp(0.0, 1.0);
    return (
      c: LatLng(c.latitude + (nc.latitude - c.latitude) * k,
          c.longitude + (nc.longitude - c.longitude) * k),
      r: r + (nr - r) * k,
      nc: nc,
      nr: nr,
      phase: phase,
      left: max(0, total - t),
      over: t >= total,
    );
  }

  Future<void> sync() async {
    if (syncing) return;
    syncing = true;
    try {
      final data = await api('GET', widget.game);
      if (!mounted) return;
      g = (data as Map?) ?? {};
      final p = pos;
      if (p != null && me.isNotEmpty) {
        final up = <String, Object>{'lat': p.latitude, 'lng': p.longitude};
        if (playing && me['runner'] != true && me['alive'] == true) {
          final z = zone();
          final every = z.phase == 3 ? 0 : (g['cfg']['ping'] as int) * 60;
          final s = every == 0
              ? now()
              : (now() - (g['start'] as int)) ~/ (every * 1000);
          if (s != slot || me['plat'] == null) {
            slot = s;
            up['plat'] = p.latitude;
            up['plng'] = p.longitude;
          }
          if (const Distance().as(LengthUnit.Meter, p, z.c) > z.r) {
            outSince ??= now();
            if (now() - outSince! > 60000) up['alive'] = false;
          } else {
            outSince = null;
          }
        }
        await api('PATCH', '${widget.game}/players/${widget.id}', up);
      }
      offline = false;
    } catch (_) {
      offline = true;
    } finally {
      syncing = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> start() async {
    final list = players.values;
    if (pos == null ||
        !list.any((p) => p['runner'] == true) ||
        !list.any((p) => p['runner'] != true)) {
      say('Servono il GPS, almeno un Runner e un Sopravvissuto');
      return;
    }
    try {
      await api('PATCH', widget.game, {
        'state': 'play',
        'start': now(),
        'cfg': {
          'lat': pos!.latitude,
          'lng': pos!.longitude,
          'radius': radius,
          'minutes': minutes,
          'ping': pingMin
        }
      });
    } catch (_) {
      say('Connessione assente, riprova');
    }
  }

  void say(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> eliminate() async {
    var typed = '';
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
              title: const Text('Codice del Sopravvissuto'),
              content: TextField(
                  keyboardType: TextInputType.number,
                  onChanged: (v) => typed = v),
              actions: [
                FilledButton(
                    onPressed: () => Navigator.pop(c, true),
                    child: const Text('Elimina'))
              ],
            ));
    if (ok != true || !mounted || pos == null) return;
    for (final e in players.entries) {
      final p = e.value as Map;
      if (p['runner'] != true &&
          p['alive'] == true &&
          p['lat'] != null &&
          '${p['code']}' == typed.trim() &&
          const Distance().as(LengthUnit.Meter, pos!,
                  LatLng((p['lat'] as num).toDouble(), (p['lng'] as num).toDouble())) <=
              50) {
        try {
          await api('PATCH', '${widget.game}/players/${e.key}', {'alive': false});
          say('${p['name']} eliminato');
        } catch (_) {
          say('Connessione assente, riprova');
        }
        return;
      }
    }
    say('Codice errato o troppo lontano');
  }

  Widget choice(String label, List<int> values, int value, String unit,
          void Function(int) pick) =>
      Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text(label),
        for (final v in values)
          ChoiceChip(
              label: Text(v == 0 ? 'Live' : '$v $unit'),
              selected: v == value,
              onSelected: (_) => setState(() => pick(v))),
      ]);

  Widget lobby() {
    final host = g['host'] == widget.id;
    return ListView(padding: const EdgeInsets.all(16), children: [
      const Text('Codice da dare agli amici', textAlign: TextAlign.center),
      SelectableText(widget.game,
          textAlign: TextAlign.center,
          style: const TextStyle(
              fontSize: 48, letterSpacing: 8, color: survivorColor)),
      for (final e in players.entries)
        Card(
            child: ListTile(
          leading: Icon(
              e.value['runner'] == true ? Icons.directions_run : Icons.shield,
              color: e.value['runner'] == true ? runnerColor : survivorColor),
          title: Text('${e.value['name'] ?? '...'}'),
          subtitle: Text(e.value['runner'] == true ? 'Runner' : 'Sopravvissuto'),
          trailing: host
              ? Switch(
                  value: e.value['runner'] == true,
                  onChanged: (v) => api('PATCH',
                      '${widget.game}/players/${e.key}', {'runner': v}).ignore())
              : null,
        )),
      if (host) ...[
        Text('Raggio: ${radius.round()} m (centro: dove sei tu)'),
        Slider(
            min: 200,
            max: 3000,
            value: radius,
            onChanged: (v) => setState(() => radius = v)),
        choice('Durata', [20, 60, 120, 240, 360], minutes, 'min',
            (v) => minutes = v),
        choice('Ping', [0, 1, 3, 5], pingMin, 'min', (v) => pingMin = v),
        const SizedBox(height: 16),
        FilledButton(onPressed: start, child: const Text('Inizia partita')),
      ] else
        const Text('Aspetta che l’host inizi', textAlign: TextAlign.center),
    ]);
  }

  Widget match() {
    final z = zone();
    final runner = me['runner'] == true;
    final alive = me['alive'] == true;
    final survivors = players.values
        .where((p) => p['runner'] != true && p['alive'] == true)
        .length;
    final result = survivors == 0
        ? 'Vincono i Runners'
        : z.over
            ? 'Vincono i Sopravvissuti'
            : null;
    final markers = <Marker>[];
    for (final e in players.entries) {
      final p = e.value as Map;
      final mine = e.key == widget.id;
      final isRunner = p['runner'] == true;
      if (!mine && !runner && isRunner) continue; // i Sopravvissuti non vedono i Runners
      if (!isRunner && p['alive'] != true) continue;
      final ping = runner && !isRunner;
      final lat = p[ping ? 'plat' : 'lat'], lng = p[ping ? 'plng' : 'lng'];
      if (lat == null || lng == null) continue;
      markers.add(Marker(
          point: LatLng((lat as num).toDouble(), (lng as num).toDouble()),
          width: 90,
          height: 60,
          child: Column(children: [
            Icon(isRunner ? Icons.directions_run : Icons.shield,
                size: mine ? 36 : 28,
                color: isRunner ? runnerColor : survivorColor),
            Text(mine ? 'Tu' : '${p['name']}',
                style: const TextStyle(
                    color: Colors.white, backgroundColor: Colors.black87)),
          ])));
    }
    final time =
        '${z.left ~/ 3600}:${(z.left ~/ 60 % 60).toString().padLeft(2, '0')}:${(z.left % 60).toString().padLeft(2, '0')}';
    final info = result ??
        (!runner && !alive
            ? 'Sei eliminato'
            : outSince != null && !runner
                ? 'FUORI ZONA! Rientra in ${max(0, 60 - (now() - outSince!) ~/ 1000)} s'
                : runner
                    ? 'Sopravvissuti rimasti: $survivors'
                    : 'Il tuo codice: ${me['code']}');
    return Stack(children: [
      FlutterMap(
        mapController: map,
        options: MapOptions(initialCenter: pos ?? z.c, initialZoom: 15),
        children: [
          TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.example.rl_manhunt'),
          CircleLayer(circles: [
            CircleMarker(
                point: z.c,
                radius: z.r,
                useRadiusInMeter: true,
                color: Colors.blue.withAlpha(25),
                borderColor: Colors.blue,
                borderStrokeWidth: 4),
            CircleMarker(
                point: z.nc,
                radius: z.nr,
                useRadiusInMeter: true,
                color: Colors.transparent,
                borderColor: Colors.deepPurple,
                borderStrokeWidth: 2),
          ]),
          MarkerLayer(markers: markers),
          const SimpleAttributionWidget(source: Text('OpenStreetMap')),
        ],
      ),
      Positioned(
          left: 12,
          right: 12,
          top: 8,
          child: Card(
              child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text('Fase ${z.phase + 1}/4   $time\n$info',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 18, fontWeight: FontWeight.bold))))),
      Positioned(
          left: 16,
          bottom: 32,
          child: Row(children: [
            FloatingActionButton.small(
                heroTag: 'me',
                onPressed: () {
                  if (pos != null) map.move(pos!, 16);
                },
                child: const Icon(Icons.my_location)),
            const SizedBox(width: 12),
            if (runner && result == null)
              FloatingActionButton.extended(
                  heroTag: 'kill',
                  backgroundColor: runnerColor,
                  onPressed: eliminate,
                  label: const Text('Elimina')),
          ])),
    ]);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            title: Text(offline
                ? 'Connessione assente'
                : pos == null
                    ? 'Cerco il GPS...'
                    : 'Partita ${widget.game}')),
        body: SafeArea(
            child: me.isEmpty
                ? const Center(child: CircularProgressIndicator())
                : playing
                    ? match()
                    : lobby()),
      );
}
