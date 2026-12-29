// RL-MANHUNT - prototipo offline: lobby, ruoli, mappa finta, zona, ping.
// Nessun pacchetto esterno. Tempi accorciati per provarlo da casa.
import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';

void main() => runApp(MaterialApp(
      title: 'RL-MANHUNT',
      theme: ThemeData(colorSchemeSeed: Colors.indigo, brightness: Brightness.dark),
      home: const Lobby(),
    ));

class Player {
  Player(this.name, this.runner, this.pos)
      : code = 1000 + Random().nextInt(9000);
  final String name;
  bool runner, alive = true;
  Offset pos; // metri dal centro della mappa
  Offset? ping;
  int outside = 0;
  final int code;
}

class Lobby extends StatefulWidget {
  const Lobby({super.key});
  @override
  State<Lobby> createState() => _LobbyState();
}

class _LobbyState extends State<Lobby> {
  double radius = 800;
  final players = [
    Player('Tu', false, const Offset(100, 100)),
    Player('Luca', true, const Offset(-300, 0)),
    Player('Sara', false, const Offset(0, -250)),
  ];

  @override
  Widget build(BuildContext context) {
    final ok = players.any((p) => p.runner) && players.any((p) => !p.runner);
    return Scaffold(
      appBar: AppBar(title: const Text('RL-MANHUNT: lobby')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text('Raggio iniziale: ${radius.round()} m'),
        Slider(min: 300, max: 2000, value: radius,
            onChanged: (v) => setState(() => radius = v)),
        for (final p in players)
          SwitchListTile(
            title: Text(p.name),
            subtitle: Text(p.runner ? 'Runner' : 'Sopravvissuto'),
            value: p.runner,
            onChanged: (v) => setState(() => p.runner = v),
          ),
        TextButton(
          onPressed: () => setState(() => players.add(
              Player('Bot ${players.length}', false, Offset(50.0 * players.length, 80)))),
          child: const Text('Aggiungi giocatore'),
        ),
        FilledButton(
          onPressed: ok
              ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => Game(
                  radius,
                  [for (final p in players) Player(p.name, p.runner, p.pos)])))
              : null,
          child: const Text('Inizia partita'),
        ),
      ]),
    );
  }
}

class Game extends StatefulWidget {
  const Game(this.radius, this.players, {super.key});
  final double radius;
  final List<Player> players;
  @override
  State<Game> createState() => _GameState();
}

class _GameState extends State<Game> {
  static const phases = 3, waitS = 30, closeS = 20, graceS = 15, endS = 45;
  late double r = widget.radius, oldR = r, nextR = r;
  Offset c = Offset.zero, oldC = Offset.zero, nextC = Offset.zero;
  int phase = 1, t = 0, clock = 0, me = 0;
  String? result;
  late final Timer timer;

  bool get endgame => phase > phases;
  bool get closing => !endgame && t >= waitS;

  @override
  void initState() {
    super.initState();
    planNext();
    sendPing();
    timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(tick));
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  // Il prossimo cerchio sta sempre dentro quello attuale.
  void planNext() {
    oldR = r;
    oldC = c;
    nextR = r * 0.55;
    final a = Random().nextDouble() * 2 * pi;
    nextC = c + Offset(cos(a), sin(a)) * (Random().nextDouble() * (r - nextR));
  }

  void sendPing() {
    for (final p in widget.players) {
      if (!p.runner && p.alive) p.ping = p.pos;
    }
  }

  void tick() {
    if (result != null) return;
    t++;
    clock++;
    if (closing) {
      final k = (t - waitS) / closeS;
      r = oldR + (nextR - oldR) * k;
      c = Offset.lerp(oldC, nextC, k)!;
      if (t >= waitS + closeS) {
        phase++;
        t = 0;
        if (!endgame) planNext();
      }
    }
    if (clock % (endgame ? 2 : 15) == 0) sendPing();
    for (final p in widget.players.where((p) => p.alive && !p.runner)) {
      p.outside = (p.pos - c).distance > r ? p.outside + 1 : 0;
      if (p.outside >= graceS) p.alive = false;
    }
    checkEnd();
  }

  void checkEnd() {
    if (!widget.players.any((p) => !p.runner && p.alive)) {
      result = 'Vincono i Runners';
    } else if (endgame && t >= endS) {
      result = 'Vincono i Sopravvissuti';
    }
  }

  // Il Runner elimina inserendo il codice che il Sopravvissuto gli mostra.
  Future<void> eliminate() async {
    var typed = '';
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Codice del Sopravvissuto'),
        content: TextField(
            keyboardType: TextInputType.number, onChanged: (v) => typed = v),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Conferma')),
        ],
      ),
    );
    if (!mounted) return;
    setState(() {
      for (final p in widget.players) {
        if (!p.runner && '${p.code}' == typed) p.alive = false;
      }
      checkEnd();
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.players[me];
    final status = result ??
        (endgame
            ? 'Endgame: ${endS - t} s'
            : closing
                ? 'Fase $phase: il cerchio si chiude'
                : 'Fase $phase: chiusura tra ${waitS - t} s');
    final info = !p.alive
        ? 'Eliminato'
        : p.runner
            ? 'Runner: vedi solo i ping'
            : p.outside > 0
                ? 'FUORI ZONA! Rientra in ${graceS - p.outside} s'
                : 'Il tuo codice: ${p.code}';
    return Scaffold(
      appBar: AppBar(title: Text(status)),
      body: SafeArea(
        child: Column(children: [
          DropdownButton<int>(
            value: me,
            items: [
              for (var i = 0; i < widget.players.length; i++)
                DropdownMenuItem(value: i, child: Text('Giochi come ${widget.players[i].name}'))
            ],
            onChanged: (v) => setState(() => me = v!),
          ),
          Text(info),
          Expanded(
            child: Center(
              child: AspectRatio(
                aspectRatio: 1,
                child: LayoutBuilder(builder: (_, box) {
                  final scale = box.maxWidth / (widget.radius * 2.4);
                  final half = Offset(box.maxWidth / 2, box.maxWidth / 2);
                  return GestureDetector(
                    onTapDown: (d) => setState(() {
                      if (p.alive && result == null) {
                        p.pos = (d.localPosition - half) / scale;
                      }
                    }),
                    child: CustomPaint(
                        size: Size.infinite, painter: FakeMap(this, p, scale)),
                  );
                }),
              ),
            ),
          ),
          const Text('Tocca la mappa per muoverti'),
          if (p.runner && result == null)
            FilledButton(onPressed: eliminate, child: const Text('Elimina')),
          const SizedBox(height: 12),
        ]),
      ),
    );
  }
}

class FakeMap extends CustomPainter {
  FakeMap(this.g, this.viewer, this.scale);
  final _GameState g;
  final Player viewer;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF26332E));
    final road = Paint()
      ..color = Colors.white12
      ..strokeWidth = 6;
    for (var x = 20.0; x < size.width; x += 60) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), road);
      canvas.drawLine(Offset(0, x), Offset(size.width, x), road);
    }
    Offset at(Offset m) => size.center(Offset.zero) + m * scale;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    canvas.drawCircle(at(g.c), g.r * scale, line..color = Colors.lightBlueAccent);
    if (!g.endgame) {
      canvas.drawCircle(at(g.nextC), g.nextR * scale, line..color = Colors.white);
    }
    for (final p in g.widget.players.where((p) => p.alive)) {
      // Il Runner vede i Sopravvissuti solo all'ultimo ping.
      final Offset? pos = p == viewer || p.runner == viewer.runner
          ? p.pos
          : (viewer.runner ? p.ping : null);
      if (pos == null) continue;
      canvas.drawCircle(at(pos), p == viewer ? 10 : 7,
          Paint()..color = p.runner ? Colors.redAccent : Colors.amber);
    }
  }

  @override
  bool shouldRepaint(FakeMap old) => true;
}
