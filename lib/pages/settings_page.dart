import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_updater.dart';
import '../services/gemini.dart';
import '../studio/palette.dart';
import '../studio/style_plan.dart';
import '../widgets/backup_card.dart';

/// Os ajustes do app: a chave do Gemini de cada pessoa e o que ele pode receber.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, this.gemini = Gemini.new});
  final Gemini Function(String key) gemini;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _text = TextEditingController();
  final _style = TextEditingController();
  GeminiSettings? _settings;
  bool _checking = false;
  String? _problem;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final settings = await GeminiSettings.load();
    final style = await VideoStyle.load();
    if (mounted) setState(() { _settings = settings; _style.text = style; });
  }

  @override
  void dispose() {
    _text.dispose();
    _style.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final copied = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (!mounted) return;
    final key = GeminiSettings.cleanKey(copied);
    setState(() {
      _problem = key.isEmpty ? 'Não tem nada copiado. Copie a chave no site do Google primeiro.' : null;
      if (key.isNotEmpty) _text.text = key;
    });
  }

  Future<void> _keep(GeminiSettings settings) async {
    await settings.save();
    if (mounted) setState(() => _settings = settings);
  }

  Future<void> _save() async {
    final key = GeminiSettings.cleanKey(_text.text);
    if (key.isEmpty) return setState(() => _problem = 'Cole a sua chave primeiro.');
    FocusScope.of(context).unfocus();
    setState(() { _checking = true; _problem = null; });
    final gemini = widget.gemini(key);
    String? problem;
    try {
      await gemini.check();
    } on GeminiProblem catch (error) {
      problem = error.message;
    } on Object {
      problem = 'O Gemini não aceitou a chave. Veja se copiou ela inteira.';
    } finally {
      gemini.close();
    }
    if (!mounted) return;
    if (problem == null) {
      // Outra chave pode ser de outra conta do Google, então o app avisa de novo.
      await _keep(GeminiSettings(key: key));
      _text.clear();
    }
    if (mounted) setState(() { _checking = false; _problem = problem; });
  }

  Future<void> _forget() async {
    await _keep(const GeminiSettings());
    if (mounted) setState(() => _problem = null);
  }

  void _how() => showModalBottomSheet<void>(context: context, backgroundColor: Palette.surface, showDragHandle: true,
    isScrollControlled: true, builder: (context) => const _HowTo());

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    return Scaffold(
      appBar: AppBar(title: const Text('Ajustes')),
      body: settings == null ? const Center(child: CircularProgressIndicator())
        : ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 28), children: [
          _Card(children: [
            Row(children: [
              Container(width: 40, height: 40, decoration: BoxDecoration(color: Palette.blue, borderRadius: BorderRadius.circular(12)),
                child: const Icon(Icons.visibility, color: Palette.navy, size: 22)),
              const SizedBox(width: 12),
              Expanded(child: Semantics(container: true, header: true,
                child: const Text('Chave do Gemini', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)))),
            ]),
            const SizedBox(height: 14),
            const Text('Com ela, o app enxerga o seu vídeo para acertar o zoom e escolher os efeitos sonoros pelas cenas, '
                'além de achar as frases repetidas e escrever a legenda bem mais rápido.', style: TextStyle(height: 1.4)),
            const SizedBox(height: 16),
            if (settings.hasKey) ...[
              Row(children: [
                const Icon(Icons.check_circle, color: Palette.voice, size: 20),
                const SizedBox(width: 8),
                const Expanded(child: Text('Chave salva e funcionando.', style: TextStyle(fontWeight: FontWeight.w600))),
                TextButton(onPressed: _forget, child: const Text('Tirar')),
              ]),
              const SizedBox(height: 6),
              _Choice(title: 'Escutar a fala', text: 'O som da fala vai para o Google', value: settings.sound ?? false,
                onChanged: (value) => _keep(settings.copyWith(sound: value))),
              _Choice(title: 'Enxergar o vídeo', text: 'O vídeo reduzido e fotos dele vão para o Google', value: settings.pictures ?? false,
                onChanged: (value) => _keep(settings.copyWith(pictures: value))),
              _Choice(title: 'Seguir o meu estilo', text: 'O seu texto e a fala por escrito vão para o Google', value: settings.style ?? false,
                onChanged: (value) => _keep(settings.copyWith(style: value))),
            ] else ...[
              TextField(controller: _text, enabled: !_checking, obscureText: true, enableSuggestions: false, autocorrect: false,
                decoration: InputDecoration(hintText: 'Cole a sua chave aqui', filled: true, fillColor: Palette.background,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                  suffixIcon: Padding(padding: const EdgeInsets.all(6), child: FilledButton.tonal(
                    style: FilledButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                    onPressed: _checking ? null : _paste, child: const Text('Colar'))))),
              const SizedBox(height: 12),
              FilledButton(style: FilledButton.styleFrom(backgroundColor: Palette.red, foregroundColor: Colors.white,
                  minimumSize: const Size.fromHeight(50)),
                onPressed: _checking ? null : _save, child: Text(_checking ? 'Conferindo com o Google…' : 'Salvar chave')),
              const SizedBox(height: 6),
              TextButton.icon(onPressed: _how, icon: const Icon(Icons.help_outline, size: 20),
                label: const Text('Como pegar a minha chave')),
            ],
            // Separado do resto para quem usa o leitor de tela ouvir o aviso.
            if (_problem case final problem?) Semantics(container: true, liveRegion: true, child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(problem, style: TextStyle(color: Theme.of(context).colorScheme.error)))),
          ]),
          const SizedBox(height: 14),
          _Card(children: [
            Row(children: [
              Container(width: 40, height: 40, decoration: BoxDecoration(color: Palette.voice, borderRadius: BorderRadius.circular(12)),
                child: const Icon(Icons.edit_note, color: Palette.navy, size: 24)),
              const SizedBox(width: 12),
              Expanded(child: Semantics(container: true, header: true,
                child: const Text('Meu estilo de vídeo', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)))),
            ]),
            const SizedBox(height: 14),
            const Text('Escreva como são os seus vídeos. No “Montar tudo”, a IA segue o seu texto para saber onde cortar e onde '
                'pôr zoom e transição.', style: TextStyle(height: 1.4)),
            const SizedBox(height: 14),
            TextField(controller: _style, minLines: 6, maxLines: 12, maxLength: VideoStyle.longest,
              textCapitalization: TextCapitalization.sentences, onChanged: VideoStyle.save,
              decoration: InputDecoration(filled: true, fillColor: Palette.background, counterText: '', hintMaxLines: 8,
                hintText: 'Exemplo: meus vídeos são de curiosidades, rápidos e animados. Corte as pausas e as partes em que eu '
                    'enrolo. Deixe um suspense antes da resposta. Dê zoom rápido nas palavras fortes e use só clarão nas trocas.',
                hintStyle: const TextStyle(color: Palette.muted, height: 1.4),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)))),
            const SizedBox(height: 8),
            Text(settings.hasKey ? 'Fica salvo sozinho, só neste celular.'
                : 'Fica salvo sozinho, só neste celular. Para a IA usar, ponha a sua chave do Gemini aqui em cima.',
              style: const TextStyle(fontSize: 12.5, color: Palette.muted)),
          ]),
          const SizedBox(height: 14),
          const _Card(children: [
            _Fact(Icons.lock_outline, 'A chave e o seu estilo ficam só neste celular.'),
            SizedBox(height: 14),
            _Fact(Icons.cloud_upload_outlined, 'Quando você usar, vão para o Google o som da fala, fotos do vídeo, ou o texto do seu estilo com a fala por escrito. '
                'O app avisa antes da primeira vez de cada um. Na chave grátis, o Google pode usar o que recebe para melhorar os produtos dele.'),
            SizedBox(height: 14),
            _Fact(Icons.check_circle_outline, 'Sem chave, todo o resto funciona igual.'),
          ]),
          const SizedBox(height: 14),
          const BackupCard(),
          const SizedBox(height: 14),
          Material(color: Palette.surface, borderRadius: BorderRadius.circular(18), clipBehavior: Clip.antiAlias,
            child: ListTile(leading: const Icon(Icons.info_outline), title: const Text('Sobre o app'),
              trailing: const Icon(Icons.chevron_right, color: Palette.muted),
              onTap: () => showAboutDialog(
                context: context, applicationName: 'Editor Automático', applicationVersion: AppBuild.version,
                applicationLegalese: 'O app trabalha no seu celular. Só vai alguma coisa sua para fora se você puser '
                    'uma chave do Gemini e aceitar usar.'))),
        ]));
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Material(color: Palette.surface, borderRadius: BorderRadius.circular(18),
    child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children)));
}

class _Fact extends StatelessWidget {
  const _Fact(this.icon, this.text);
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Icon(icon, color: Palette.blue, size: 20),
    const SizedBox(width: 12),
    Expanded(child: Text(text, style: const TextStyle(fontSize: 13.5, height: 1.4))),
  ]);
}

class _Choice extends StatelessWidget {
  const _Choice({required this.title, required this.text, required this.value, required this.onChanged});
  final String title;
  final String text;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => SwitchListTile(contentPadding: EdgeInsets.zero, value: value, onChanged: onChanged,
    title: Text(title), subtitle: Text(text, style: const TextStyle(fontSize: 12.5, color: Palette.muted)));
}

class _HowTo extends StatelessWidget {
  const _HowTo();
  static const _site = 'https://aistudio.google.com/apikey';

  @override
  Widget build(BuildContext context) {
    Widget step(int number, String text) => Padding(padding: const EdgeInsets.only(bottom: 12), child: Row(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        CircleAvatar(radius: 13, backgroundColor: Palette.blue, foregroundColor: Palette.navy,
          child: Text('$number', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700))),
        const SizedBox(width: 12),
        Expanded(child: Padding(padding: const EdgeInsets.only(top: 2), child: Text(text, style: const TextStyle(height: 1.35)))),
      ]));
    return SafeArea(child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(20, 0, 20, 20), child: Column(
      mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Como pegar a minha chave', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        const SizedBox(height: 16),
        step(1, 'Copie o endereço abaixo e abra no navegador do celular.'),
        step(2, 'Entre com a sua conta do Google e crie uma chave de API.'),
        step(3, 'Copie a chave, volte aqui e toque em Colar.'),
        const Text('Não mostre essa chave para ninguém: quem tem ela usa o Gemini na sua conta.',
          style: TextStyle(fontSize: 12.5, color: Palette.muted)),
        const SizedBox(height: 14),
        FilledButton.icon(icon: const Icon(Icons.copy), label: const Text('Copiar endereço'), onPressed: () async {
          final messenger = ScaffoldMessenger.of(context);
          final navigator = Navigator.of(context);
          await Clipboard.setData(const ClipboardData(text: _site));
          navigator.pop();
          messenger.showSnackBar(const SnackBar(content: Text('Endereço copiado. Cole no navegador.')));
        }),
        const SizedBox(height: 8),
        const SelectableText(_site, textAlign: TextAlign.center, style: TextStyle(color: Palette.blue)),
      ])));
  }
}
