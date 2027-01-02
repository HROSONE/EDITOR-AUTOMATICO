// A galeria do Android chamada daqui mesmo, sem mudar a parte nativa do app:
// assim ela chega também a quem só baixa a atualização pequena.
//
// As peças internas do pacote jni são as que o código gerado por ele usa para
// responder ao Android. A versão dele está presa no pubspec.lock.
// ignore_for_file: invalid_use_of_internal_member
import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show PlatformDispatcher;

import 'package:jni/_internal.dart' show MethodInvocation, ProtectedJReference, ProtectedJniExtensions, JObjectPtr;
import 'package:jni/jni.dart';
import 'package:jni_flutter/jni_flutter.dart';
import 'package:path_provider/path_provider.dart';

/// Este celular não tem a tela de fotos e vídeos do Android, ou ela falhou.
class NoGallery implements Exception {
  const NoGallery(this.reason);
  final Object reason;
  @override
  String toString() => 'NoGallery: $reason';
}

/// O arquivo escolhido não coube no celular ou não deixou ser lido.
class CopyFailed implements Exception {
  const CopyFailed(this.reason);
  final Object reason;
  @override
  String toString() => 'CopyFailed: $reason';
}

typedef GalleryItem = ({String path, String name});

/// Onde o vídeo pronto foi salvo no celular.
typedef SavedVideo = ({String place, String name});

/// Abre a tela de fotos e vídeos do Android, traz cópias do que foi escolhido
/// e salva vídeos prontos direto na Galeria do celular.
class PhoneGallery {
  const PhoneGallery();

  static const _request = 0x4741;
  static const _videoFolder = 'Movies/Editor Automático';
  static Completer<List<String>>? _waiting;
  static bool _listening = false;

  /// Vazio quando a pessoa desiste. [NoGallery] quando é melhor usar os arquivos.
  Future<List<GalleryItem>> pick() async {
    try {
      return await _choose(_photos, 'galeria');
    } on CopyFailed catch (error) {
      throw NoGallery(error.reason);
    }
  }

  /// Abre a tela de arquivos já em Downloads, só com os arquivos que podem ser
  /// de projetos guardados. Nulo quando a pessoa desiste.
  Future<String?> pickBackup() async => (await _choose(_backups, 'guardados')).firstOrNull?.path;

  /// Salva o vídeo [source] direto na Galeria do celular (Movies/Editor Automático)
  /// para aparecer em Fotos/Galeria e nos Arquivos, continuando lá mesmo se o app
  /// for desinstalado. Devolve onde ficou salvo, ou nulo se não foi possível.
  Future<SavedVideo?> saveVideo(File source, {required String name, List<String>? fallbackFolders}) async {
    final fileName = videoFileName(name);
    if (Platform.isAndroid && fallbackFolders == null) {
      try {
        if (_sdkInt() >= 29) {
          return await Isolate.run(() => _saveMediaStore(source.path, fileName));
        }
      } on Object {
        // Tenta copiar direto para a pasta pública logo abaixo.
      }
    }
    final folders = fallbackFolders ??
        (Platform.isAndroid
            ? const ['/storage/emulated/0/$_videoFolder', '/storage/emulated/0/Download']
            : const <String>[]);
    for (final folder in folders) {
      try {
        await Directory(folder).create(recursive: true);
        final target = await _freeFile(folder, fileName);
        await source.copy(target.path);
        final savedName = target.uri.pathSegments.last;
        if (Platform.isAndroid) _scanFile(target.path);
        final place = folder.endsWith('Download') ? 'Downloads' : _videoFolder;
        return (place: place, name: savedName);
      } on Object {
        // Tenta a próxima pasta.
      }
    }
    return null;
  }

  static int _sdkInt() {
    try {
      final version = JClass.forName(r'android/os/Build$VERSION');
      return version.staticFieldId('SDK_INT', 'I').get(version, jint.type);
    } on Object {
      return 0;
    }
  }

  static SavedVideo _saveMediaStore(String sourcePath, String fileName) {
    final contexts = JClass.forName('android/content/Context');
    final resolver = contexts.instanceMethodId('getContentResolver', '()Landroid/content/ContentResolver;')
      .call(androidApplicationContext, JObject.type, const []);
    final resolvers = JClass.forName('android/content/ContentResolver');

    final valuesClass = JClass.forName('android/content/ContentValues');
    final putString = valuesClass.instanceMethodId('put', '(Ljava/lang/String;Ljava/lang/String;)V');
    final putInt = valuesClass.instanceMethodId('put', '(Ljava/lang/String;Ljava/lang/Integer;)V');

    final values = valuesClass.constructorId('()V').call<JObject>(valuesClass, const []);
    putString.call(values, jvoid.type, ['_display_name'.toJString(), fileName.toJString()]);
    putString.call(values, jvoid.type, ['mime_type'.toJString(), 'video/mp4'.toJString()]);
    putString.call(values, jvoid.type, ['relative_path'.toJString(), _videoFolder.toJString()]);
    putInt.call(values, jvoid.type, ['is_pending'.toJString(), JInteger(1)]);

    final videoMedia = JClass.forName(r'android/provider/MediaStore$Video$Media');
    final collection = videoMedia.staticFieldId('EXTERNAL_CONTENT_URI', 'Landroid/net/Uri;')
      .get(videoMedia, JObject.type);

    final uri = resolvers.instanceMethodId('insert', '(Landroid/net/Uri;Landroid/content/ContentValues;)Landroid/net/Uri;')
      .callNullable(resolver, JObject.type, [collection, values]);
    if (uri == null) throw const FileSystemException('MediaStore recusou o vídeo.');

    try {
      final output = resolvers.instanceMethodId('openOutputStream', '(Landroid/net/Uri;)Ljava/io/OutputStream;')
        .callNullable(resolver, JObject.type, [uri]);
      if (output == null) throw const FileSystemException('Não consegui abrir o destino do vídeo.');
      final inputs = JClass.forName('java/io/FileInputStream');
      final input = inputs.constructorId('(Ljava/lang/String;)V').call<JObject>(inputs, [sourcePath.toJString()]);
      try {
        final files = JClass.forName('android/os/FileUtils');
        files.staticMethodId('copy', '(Ljava/io/InputStream;Ljava/io/OutputStream;)J')
          .call(files, jlong.type, [input, output]);
      } finally {
        _closeQuietly(inputs, input);
        _closeQuietly(JClass.forName('java/io/OutputStream'), output);
      }

      final ready = valuesClass.constructorId('()V').call<JObject>(valuesClass, const []);
      putInt.call(ready, jvoid.type, ['is_pending'.toJString(), JInteger(0)]);
      resolvers.instanceMethodId('update', '(Landroid/net/Uri;Landroid/content/ContentValues;Ljava/lang/String;[Ljava/lang/String;)I')
        .call(resolver, jint.type, [uri, ready, null, null]);

      final actualName = _displayName(resolvers, resolver, uri) ?? fileName;
      return (place: _videoFolder, name: actualName);
    } on Object {
      try {
        resolvers.instanceMethodId('delete', '(Landroid/net/Uri;Ljava/lang/String;[Ljava/lang/String;)I')
          .call(resolver, jint.type, [uri, null, null]);
      } on Object {
        // Já removido ou indisponível.
      }
      rethrow;
    }
  }

  /// Salva um áudio (ex.: narração cortada) direto em Music/Editor Automático ou Downloads
  /// sem precisar carregar o arquivo inteiro na memória.
  Future<SavedVideo?> saveAudio(File source, {required String name, String mimeType = 'audio/mp4'}) async {
    final fileName = safeAudioFileName(name);
    if (Platform.isAndroid) {
      try {
        if (_sdkInt() >= 29) {
          return await Isolate.run(() => _saveAudioMediaStore(source.path, fileName, mimeType));
        }
      } on Object {
        // Tenta copiar direto para a pasta pública logo abaixo.
      }
    }
    for (final folder in Platform.isAndroid
        ? const ['/storage/emulated/0/Music/Editor Automático', '/storage/emulated/0/Download']
        : const <String>[]) {
      try {
        await Directory(folder).create(recursive: true);
        final target = await _freeFile(folder, fileName);
        await source.copy(target.path);
        final savedName = target.uri.pathSegments.last;
        if (Platform.isAndroid) _scanFile(target.path, mimeType: mimeType);
        final place = folder.endsWith('Download') ? 'Downloads' : 'Music/Editor Automático';
        return (place: place, name: savedName);
      } on Object {
        // Tenta a próxima pasta.
      }
    }
    return null;
  }

  static SavedVideo _saveAudioMediaStore(String sourcePath, String fileName, String mimeType) {
    const audioFolder = 'Music/Editor Automático';
    final contexts = JClass.forName('android/content/Context');
    final resolver = contexts.instanceMethodId('getContentResolver', '()Landroid/content/ContentResolver;')
      .call(androidApplicationContext, JObject.type, const []);
    final resolvers = JClass.forName('android/content/ContentResolver');

    final valuesClass = JClass.forName('android/content/ContentValues');
    final putString = valuesClass.instanceMethodId('put', '(Ljava/lang/String;Ljava/lang/String;)V');
    final putInt = valuesClass.instanceMethodId('put', '(Ljava/lang/String;Ljava/lang/Integer;)V');

    final values = valuesClass.constructorId('()V').call<JObject>(valuesClass, const []);
    putString.call(values, jvoid.type, ['_display_name'.toJString(), fileName.toJString()]);
    putString.call(values, jvoid.type, ['mime_type'.toJString(), mimeType.toJString()]);
    putString.call(values, jvoid.type, ['relative_path'.toJString(), audioFolder.toJString()]);
    putInt.call(values, jvoid.type, ['is_pending'.toJString(), JInteger(1)]);

    final audioMedia = JClass.forName(r'android/provider/MediaStore$Audio$Media');
    final collection = audioMedia.staticFieldId('EXTERNAL_CONTENT_URI', 'Landroid/net/Uri;')
      .get(audioMedia, JObject.type);

    final uri = resolvers.instanceMethodId('insert', '(Landroid/net/Uri;Landroid/content/ContentValues;)Landroid/net/Uri;')
      .callNullable(resolver, JObject.type, [collection, values]);
    if (uri == null) throw const FileSystemException('MediaStore recusou o áudio.');

    try {
      final output = resolvers.instanceMethodId('openOutputStream', '(Landroid/net/Uri;)Ljava/io/OutputStream;')
        .callNullable(resolver, JObject.type, [uri]);
      if (output == null) throw const FileSystemException('Não consegui abrir o destino do áudio.');
      final inputs = JClass.forName('java/io/FileInputStream');
      final input = inputs.constructorId('(Ljava/lang/String;)V').call<JObject>(inputs, [sourcePath.toJString()]);
      try {
        final files = JClass.forName('android/os/FileUtils');
        files.staticMethodId('copy', '(Ljava/io/InputStream;Ljava/io/OutputStream;)J')
          .call(files, jlong.type, [input, output]);
      } finally {
        _closeQuietly(inputs, input);
        _closeQuietly(JClass.forName('java/io/OutputStream'), output);
      }

      final ready = valuesClass.constructorId('()V').call<JObject>(valuesClass, const []);
      putInt.call(ready, jvoid.type, ['is_pending'.toJString(), JInteger(0)]);
      resolvers.instanceMethodId('update', '(Landroid/net/Uri;Landroid/content/ContentValues;Ljava/lang/String;[Ljava/lang/String;)I')
        .call(resolver, jint.type, [uri, ready, null, null]);

      final actualName = _displayName(resolvers, resolver, uri) ?? fileName;
      return (place: audioFolder, name: actualName);
    } on Object {
      try {
        resolvers.instanceMethodId('delete', '(Landroid/net/Uri;Ljava/lang/String;[Ljava/lang/String;)I')
          .call(resolver, jint.type, [uri, null, null]);
      } on Object {
        // Já removido ou indisponível.
      }
      rethrow;
    }
  }

  static void _closeQuietly(JClass type, JObject stream) {
    try {
      type.instanceMethodId('close', '()V').call(stream, jvoid.type, const []);
    } on Object {
      // Melhor esforço ao fechar fluxos JNI.
    }
  }

  static void _scanFile(String path, {String mimeType = 'video/mp4'}) {
    try {
      final scanner = JClass.forName('android/media/MediaScannerConnection');
      scanner.staticMethodId(
        'scanFile',
        r'(Landroid/content/Context;[Ljava/lang/String;[Ljava/lang/String;Landroid/media/MediaScannerConnection$OnScanCompletedListener;)V',
      ).call(scanner, jvoid.type, [
        androidApplicationContext,
        JArray.of(JString.type, [path.toJString()]),
        JArray.of(JString.type, [mimeType.toJString()]),
        null,
      ]);
    } on Object {
      // Melhor esforço em Androids antigos.
    }
  }

  static Future<File> _freeFile(String folder, String fileName) async {
    final dot = fileName.lastIndexOf('.');
    final stem = dot > 0 ? fileName.substring(0, dot) : fileName;
    final ext = dot > 0 ? fileName.substring(dot) : '.mp4';
    for (var i = 1; ; i++) {
      final candidate = File('$folder/${i == 1 ? '$stem$ext' : '$stem ($i)$ext'}');
      if (!await candidate.exists()) return candidate;
    }
  }

  static Future<List<GalleryItem>> _choose(JObject Function() screen, String place) async {
    if (!Platform.isAndroid) throw const NoGallery('não é Android');
    final cache = await getApplicationCacheDirectory();
    // Se o app fechou no meio da escolha anterior, esta vez vai pelos arquivos.
    final mark = File('${cache.path}/galeria-aberta');
    if (mark.existsSync()) {
      mark.deleteSync();
      throw const NoGallery('não voltou da última vez');
    }
    final List<String> chosen;
    try {
      mark.writeAsStringSync('');
      _waiting?.complete(const []);
      final waiting = _waiting = Completer<List<String>>();
      _listen();
      _open(screen());
      chosen = await waiting.future;
    } on Object catch (error) {
      _waiting = null;
      throw NoGallery(error);
    } finally {
      if (mark.existsSync()) mark.deleteSync();
    }
    if (chosen.isEmpty) return const [];
    final folder = Directory('${cache.path}/file_picker/$place-${DateTime.now().microsecondsSinceEpoch}');
    try {
      return await _bring(chosen, folder.path);
    } on Object catch (error) {
      if (folder.existsSync()) folder.deleteSync(recursive: true);
      throw CopyFailed(error);
    }
  }

  static void _open(JObject intent) {
    final activity = androidActivity(PlatformDispatcher.instance.engineId!);
    if (activity == null) throw const NoGallery('sem tela');
    JClass.forName('android/app/Activity')
      .instanceMethodId('startActivityForResult', '(Landroid/content/Intent;I)V')
      .call(activity, jvoid.type, [intent, JValueInt(_request)]);
  }

  static JObject _backups() {
    final intents = JClass.forName('android/content/Intent');
    final intent = intents.constructorId('(Ljava/lang/String;)V')
      .call<JObject>(intents, ['android.intent.action.OPEN_DOCUMENT'.toJString()]);
    intents.instanceMethodId('addCategory', '(Ljava/lang/String;)Landroid/content/Intent;')
      .call(intent, JObject.type, ['android.intent.category.OPENABLE'.toJString()]);
    intents.instanceMethodId('setType', '(Ljava/lang/String;)Landroid/content/Intent;')
      .call(intent, JObject.type, ['*/*'.toJString()]);
    // Sem as fotos e os vídeos no meio. O último tipo é o de quem o celular não reconhece.
    intents.instanceMethodId('putExtra', '(Ljava/lang/String;[Ljava/lang/String;)Landroid/content/Intent;')
      .call(intent, JObject.type, ['android.intent.extra.MIME_TYPES'.toJString(), JArray.of(JString.type, [
        for (final type in ['application/x-tar', 'application/tar', 'application/x-gtar', 'application/octet-stream'])
          type.toJString()])]);
    final documents = JClass.forName('android/provider/DocumentsContract');
    final downloads = documents.staticMethodId('buildDocumentUri',
      '(Ljava/lang/String;Ljava/lang/String;)Landroid/net/Uri;')
      .call(documents, JObject.type, ['com.android.externalstorage.documents'.toJString(), 'primary:Download'.toJString()]);
    intents.instanceMethodId('putExtra', '(Ljava/lang/String;Landroid/os/Parcelable;)Landroid/content/Intent;')
      .call(intent, JObject.type, ['android.provider.extra.INITIAL_URI'.toJString(), downloads]);
    return intent;
  }

  static JObject _photos() {
    final intents = JClass.forName('android/content/Intent');
    final intent = intents.constructorId('(Ljava/lang/String;)V')
      .call<JObject>(intents, ['android.provider.action.PICK_IMAGES'.toJString()]);
    intents.instanceMethodId('putExtra', '(Ljava/lang/String;I)Landroid/content/Intent;')
      .call(intent, JObject.type, ['android.provider.extra.PICK_IMAGES_MAX'.toJString(), JValueInt(_most())]);
    // Onde o Android sabe fazer isto, os itens chegam na ordem dos toques.
    intents.instanceMethodId('putExtra', '(Ljava/lang/String;Z)Landroid/content/Intent;')
      .call(intent, JObject.type, ['android.provider.extra.PICK_IMAGES_IN_ORDER'.toJString(), true]);
    return intent;
  }

  /// Pedir mais do que o celular aceita fecha a tela na hora.
  static int _most() {
    try {
      final store = JClass.forName('android/provider/MediaStore');
      final most = store.staticMethodId('getPickImagesMaxLimit', '()I').call(store, jint.type, const []);
      return most > 1 ? most : 50;
    } on Object {
      return 50;
    }
  }

  /// O Android entrega a resposta à tela do app; este ouvinte a recebe junto
  /// com os dos outros plugins.
  static void _listen() {
    if (_listening) return;
    final engines = JClass.forName('io/flutter/embedding/engine/FlutterEngine');
    final engine = engines.staticMethodId('engineForId', '(J)Lio/flutter/embedding/engine/FlutterEngine;')
      .callNullable(engines, JObject.type, [PlatformDispatcher.instance.engineId!]);
    if (engine == null) throw const NoGallery('sem motor');
    final plugins = engines.instanceMethodId('getPlugins', '()Lio/flutter/embedding/engine/plugins/PluginRegistry;')
      .call(engine, JObject.type, const []);

    final port = RawReceivePort((Object? message) {
      if (message == null) return;
      final call = MethodInvocation.fromMessage(message as List<dynamic>);
      ProtectedJniExtensions.returnResult(call.result, _answer(call));
    });
    final maker = JImplementer();
    for (final type in [
      r'io.flutter.embedding.engine.plugins.FlutterPlugin',
      r'io.flutter.embedding.engine.plugins.activity.ActivityAware',
      r'io.flutter.plugin.common.PluginRegistry$ActivityResultListener',
    ]) {
      maker.add(type, port, _entry, const []);
    }
    final listener = _listener = maker.implement<JObject>();
    JClass.forName('io/flutter/embedding/engine/plugins/PluginRegistry')
      .instanceMethodId('add', '(Lio/flutter/embedding/engine/plugins/FlutterPlugin;)V')
      .call(plugins, jvoid.type, [listener]);
    if (!_attached) throw const NoGallery('a tela não respondeu');
    _listening = true;
  }

  static JObject? _listener;
  static bool _attached = false;

  static final Pointer<NativeFunction<JObjectPtr Function(Int64, JObjectPtr, JObjectPtr)>> _entry =
    Pointer.fromFunction(_enter);
  static JObjectPtr _enter(int port, JObjectPtr method, JObjectPtr args) =>
    _answer(MethodInvocation.fromAddresses(0, method.address, args.address));

  static JObjectPtr _answer(MethodInvocation call) {
    try {
      final method = call.methodDescriptor.toDartString(releaseOriginal: true);
      final args = call.args;
      if (method.startsWith('onAttachedToActivity(') || method.startsWith('onReattachedToActivity')) {
        JClass.forName('io/flutter/embedding/engine/plugins/activity/ActivityPluginBinding')
          .instanceMethodId('addActivityResultListener',
            r'(Lio/flutter/plugin/common/PluginRegistry$ActivityResultListener;)V')
          .call(args![0]!, jvoid.type, [_listener]);
        _attached = true;
      } else if (method.startsWith('onActivityResult(')) {
        final mine = (args![0]! as JInteger).intValue() == _request;
        if (mine) {
          final waiting = _waiting;
          _waiting = null;
          try {
            final chosen = _uris((args[1]! as JInteger).intValue(), args[2]);
            waiting?.complete(chosen);
          } on Object catch (error) {
            waiting?.completeError(error);
          }
        }
        return mine.toJBoolean().reference.toPointer();
      }
    } on Object catch (error) {
      return ProtectedJniExtensions.newDartException(error);
    }
    return nullptr;
  }

  static List<String> _uris(int code, JObject? intent) {
    if (code != -1 || intent == null) return const [];
    final intents = JClass.forName('android/content/Intent');
    final many = intents.instanceMethodId('getClipData', '()Landroid/content/ClipData;')
      .callNullable(intent, JObject.type, const []);
    if (many == null) {
      final one = intents.instanceMethodId('getData', '()Landroid/net/Uri;').callNullable(intent, JObject.type, const []);
      return [if (one != null) one.toString()];
    }
    final clips = JClass.forName('android/content/ClipData');
    final items = JClass.forName(r'android/content/ClipData$Item');
    final count = clips.instanceMethodId('getItemCount', '()I').call(many, jint.type, const []);
    return [
      for (var index = 0; index < count; index++)
        items.instanceMethodId('getUri', '()Landroid/net/Uri;').call(
          clips.instanceMethodId('getItemAt', r'(I)Landroid/content/ClipData$Item;')
            .call(many, JObject.type, [JValueInt(index)]), JObject.type, const []).toString(),
    ];
  }

  /// Copia cada item inteiro, sem espremer, fora da linha da tela para ela não travar.
  static Future<List<GalleryItem>> _bring(List<String> chosen, String folder) => Isolate.run(() {
    final contexts = JClass.forName('android/content/Context');
    final resolver = contexts.instanceMethodId('getContentResolver', '()Landroid/content/ContentResolver;')
      .call(androidApplicationContext, JObject.type, const []);
    final uris = JClass.forName('android/net/Uri');
    return [
      for (final (index, text) in chosen.indexed)
        _copy(resolver, uris.staticMethodId('parse', '(Ljava/lang/String;)Landroid/net/Uri;')
          .call(uris, JObject.type, [text.toJString()]), Directory('$folder/$index')..createSync(recursive: true), index),
    ];
  });

  static GalleryItem _copy(JObject resolver, JObject uri, Directory folder, int index) {
    final resolvers = JClass.forName('android/content/ContentResolver');
    final name = galleryName(
      _displayName(resolvers, resolver, uri),
      resolvers.instanceMethodId('getType', '(Landroid/net/Uri;)Ljava/lang/String;')
        .callNullable(resolver, JString.type, [uri])?.toDartString(),
      index);
    final path = '${folder.path}/$name';
    final input = resolvers.instanceMethodId('openInputStream', '(Landroid/net/Uri;)Ljava/io/InputStream;')
      .call(resolver, JObject.type, [uri]);
    final outputs = JClass.forName('java/io/FileOutputStream');
    final output = outputs.constructorId('(Ljava/lang/String;)V').call<JObject>(outputs, [path.toJString()]);
    try {
      final files = JClass.forName('android/os/FileUtils');
      files.staticMethodId('copy', '(Ljava/io/InputStream;Ljava/io/OutputStream;)J')
        .call(files, jlong.type, [input, output]);
    } finally {
      _closeQuietly(outputs, output);
      _closeQuietly(JClass.forName('java/io/InputStream'), input);
    }
    return (path: path, name: name);
  }

  static String? _displayName(JClass resolvers, JObject resolver, JObject uri) {
    try {
      final columns = JArray.of(JString.type, ['_display_name'.toJString()]);
      final cursor = resolvers.instanceMethodId('query', '(Landroid/net/Uri;[Ljava/lang/String;Ljava/lang/String;'
        '[Ljava/lang/String;Ljava/lang/String;)Landroid/database/Cursor;')
        .callNullable(resolver, JObject.type, [uri, columns, null, null, null]);
      if (cursor == null) return null;
      final cursors = JClass.forName('android/database/Cursor');
      try {
        if (!cursors.instanceMethodId('moveToFirst', '()Z').call(cursor, jboolean.type, const [])) return null;
        return cursors.instanceMethodId('getString', '(I)Ljava/lang/String;')
          .callNullable(cursor, JString.type, [JValueInt(0)])?.toDartString();
      } finally {
        cursors.instanceMethodId('close', '()V').call(cursor, jvoid.type, const []);
      }
    } on Object {
      return null;
    }
  }
}

/// O nome do arquivo da cópia. O final vem do tipo quando a galeria não diz.
String galleryName(String? shown, String? type, int index) {
  var name = (shown ?? '').split('/').last.replaceAll(RegExp(r'[\x00-\x1f]'), '').trim();
  if (name.startsWith('.')) name = name.replaceFirst(RegExp(r'^\.+'), '');
  if (RegExp(r'\.[A-Za-z0-9]{2,5}$').hasMatch(name)) return name;
  const endings = {
    'video/mp4': 'mp4', 'video/quicktime': 'mov', 'video/x-matroska': 'mkv', 'video/webm': 'webm', 'video/3gpp': '3gp',
    'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp', 'image/heic': 'heic', 'image/heif': 'heif', 'image/gif': 'gif',
  };
  final video = type?.startsWith('video/') ?? false;
  final ending = endings[type] ?? (video ? 'mp4' : 'jpg');
  return '${name.isEmpty ? '${video ? 'video' : 'foto'}-${index + 1}' : name}.$ending';
}

/// Nome seguro de arquivo MP4 para salvar na Galeria do celular.
String videoFileName(String title) {
  var clean = title
      .replaceAll(RegExp(r'\.mp4$', caseSensitive: false), '')
      .replaceAll(RegExp(r'[^\p{L}\p{N} _-]', unicode: true), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (clean.isEmpty) clean = 'video';
  if (clean.length > 80) clean = clean.substring(0, 80).trim();
  return '$clean.mp4';
}

/// Nome seguro de arquivo de áudio preservando a extensão (.m4a ou .wav).
String safeAudioFileName(String title) {
  final dot = title.lastIndexOf('.');
  final rawExt = dot > 0 ? title.substring(dot + 1).toLowerCase() : 'm4a';
  final ext = rawExt == 'wav' || rawExt == 'mp3' || rawExt == 'm4a' ? rawExt : 'm4a';
  final rawBase = dot > 0 ? title.substring(0, dot) : title;
  var clean = rawBase
      .replaceAll(RegExp(r'[^\p{L}\p{N} _-]', unicode: true), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (clean.isEmpty) clean = 'narracao';
  if (clean.length > 80) clean = clean.substring(0, 80).trim();
  return '$clean.$ext';
}
