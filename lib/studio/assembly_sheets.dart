import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../pages/settings_page.dart';
import '../services/gemini.dart';
import 'assembly.dart';
import 'palette.dart';
import 'style_plan.dart';

/// O que a tesoura pergunta. Devolve verdadeiro para montar tudo e falso para só
/// cortar.
class BuildChoiceSheet extends StatelessWidget {
  const BuildChoiceSheet({super.key});

  @override
  Widget build(BuildContext context) {
    Widget choice(IconData icon, String title, String text, bool all) => Padding(padding: const EdgeInsets.only(top: 12),
      child: Material(color: all ? Palette.red : Palette.line, borderRadius: BorderRadius.circular(18), clipBehavior: Clip.antiAlias,
        child: InkWell(onTap: () => Navigator.pop(context, all), child: Padding(padding: const EdgeInsets.all(16), child: Row(children: [
          Icon(icon, size: 30, color: Colors.white),
          const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: Colors.white)),
            const SizedBox(height: 3),
            Text(text, style: const TextStyle(fontSize: 13, height: 1.35, color: Colors.white)),
          ])),
        ])))));
    return SafeArea(child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('O que você quer fazer?', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        choice(Icons.auto_awesome, 'Montar tudo', 'O app corta, põe legenda, zoom, efeitos sonoros e mais. Você escolhe.', true),
        choice(Icons.content_cut, 'Apenas cortes', 'Só tira as pausas da fala.', false),
      ])));
  }
}

/// A lista de marcar do “Montar tudo”. Devolve o que ficou marcado e guarda a
/// escolha para a próxima vez.
class AssemblySheet extends StatefulWidget {
  const AssemblySheet({super.key});

  @override
  State<AssemblySheet> createState() => _AssemblySheetState();
}

class _AssemblySheetState extends State<AssemblySheet> {
  static const _saved = 'assembly_steps';

  /// Quem guardou a lista antes de existir o estilo recebe ele marcado uma vez.
  static const _knowsStyle = 'assembly_knows_style';
  static const _icons = {
    AssemblyStep.style: (Icons.edit_note, Palette.voice),
    AssemblyStep.pauses: (Icons.content_cut, Colors.white),
    AssemblyStep.retakes: (Icons.replay, Palette.blue),
    AssemblyStep.captions: (Icons.subtitles_outlined, Palette.caption),
    AssemblyStep.moves: (Icons.zoom_in, Palette.blue),
    AssemblyStep.joins: (Icons.compare_arrows, Palette.blue),
    AssemblyStep.effects: (Icons.graphic_eq, Palette.effect),
    AssemblyStep.eyes: (Icons.visibility, Palette.voice),
  };

  Set<AssemblyStep>? _chosen;
  bool _hasKey = false;
  bool _hasStyle = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final settings = await GeminiSettings.load();
    final prefs = await SharedPreferences.getInstance();
    final names = prefs.getStringList(_saved);
    final style = await VideoStyle.load();
    if (!mounted) return;
    setState(() {
      _hasKey = settings.hasKey;
      _hasStyle = style.isNotEmpty;
      _chosen ??= names == null ? AssemblyStep.usual
          : {for (final step in AssemblyStep.values) if (names.contains(step.name) || step == AssemblyStep.style && !(prefs.getBool(_knowsStyle) ?? false)) step};
    });
  }

  /// O que falta para o app poder fazer [step], ou nulo.
  String? _missing(AssemblyStep step) => switch (step) {
    AssemblyStep.style when !_hasStyle => 'Toque para escrever como são os seus vídeos',
    AssemblyStep.style || AssemblyStep.eyes when !_hasKey => 'Toque para pôr a sua chave do Gemini',
    _ => null,
  };

  Future<void> _tap(AssemblyStep step) async {
    if (_missing(step) != null) {
      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SettingsPage()));
      final hasKey = (await GeminiSettings.load()).hasKey;
      final style = await VideoStyle.load();
      if (mounted) setState(() { _hasKey = hasKey; _hasStyle = style.isNotEmpty; });
      return;
    }
    setState(() => _chosen = AssemblyStep.toggle(_chosen!, step));
  }

  Future<void> _go() async {
    final navigator = Navigator.of(context);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_saved, [for (final step in _chosen!) step.name]);
    await prefs.setBool(_knowsStyle, true);
    navigator.pop({for (final step in _chosen!) if (_missing(step) == null) step});
  }

  @override
  Widget build(BuildContext context) {
    final chosen = _chosen;
    if (chosen == null) return const SizedBox(height: 320, child: Center(child: CircularProgressIndicator()));
    bool on(AssemblyStep step) => chosen.contains(step) && _missing(step) == null;
    // O estilo só diz como fazer o que estiver marcado.
    final any = AssemblyStep.values.any((step) => step != AssemblyStep.style && on(step));
    return SafeArea(child: ConstrainedBox(constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.86),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 10), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Montar tudo', style: TextStyle(fontFamily: 'Anton', fontSize: 26)),
          Text('Desmarque o que você não quer.', style: TextStyle(color: Palette.muted)),
        ])),
        Flexible(child: ListView(shrinkWrap: true, padding: const EdgeInsets.symmetric(horizontal: 20), children: [
          for (final step in AssemblyStep.values)
            MergeSemantics(child: InkWell(key: ValueKey(step), borderRadius: BorderRadius.circular(12), onTap: () => _tap(step),
              child: Padding(padding: const EdgeInsets.symmetric(vertical: 7), child: Row(children: [
                Container(width: 40, height: 40,
                  decoration: BoxDecoration(color: Palette.background, borderRadius: BorderRadius.circular(12)),
                  child: Icon(_icons[step]!.$1, color: _icons[step]!.$2, size: 22)),
                const SizedBox(width: 14),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(step.title, style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600,
                    color: on(step) ? null : Palette.muted)),
                  Text(_missing(step) ?? step.text,
                    style: const TextStyle(fontSize: 12.5, color: Palette.muted)),
                ])),
                // Quem recebe o toque é a linha inteira.
                ExcludeFocus(child: IgnorePointer(child: Checkbox(value: on(step), onChanged: (_) {},
                  activeColor: Palette.red, checkColor: Colors.white))),
              ])))),
        ])),
        Padding(padding: const EdgeInsets.fromLTRB(20, 12, 20, 14), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          FilledButton(style: FilledButton.styleFrom(backgroundColor: Palette.red, foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(52)),
            onPressed: any ? _go : null, child: const Text('Montar meu vídeo', style: TextStyle(fontSize: 16))),
          const SizedBox(height: 8),
          const Text('Depois você confere e muda o que quiser.', textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: Palette.muted)),
        ])),
      ])));
  }
}
