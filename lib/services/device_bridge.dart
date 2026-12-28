import 'package:flutter/services.dart';

/// Conversa com o lado Android (android_config/MainActivity.kt). Em qualquer
/// lugar onde ele não exista, como nos testes, tudo vira "não sei" e o app segue.
class DeviceBridge {
  static const _channel = MethodChannel('editor_automatico/aparelho');

  static Future<T?> _call<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Não deixa a tela apagar no meio de um processamento longo.
  static Future<void> keepScreenOn(bool on) => _call<void>('telaLigada', on);

  static Future<int?> totalMemoryBytes() => _call<int>('memoriaTotal');
  static Future<int?> freeStorageBytes() => _call<int>('espacoLivre');

  /// Fecha e abre o app de novo, para a atualização baixada entrar em uso.
  static Future<bool> restart() async => await _call<bool>('reiniciar') ?? false;

  static Future<bool> openUrl(String url) async => await _call<bool>('abrirPagina', url) ?? false;
}
