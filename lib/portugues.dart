import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Os textos prontos do Flutter (copiar, colar, fechar, licenças) em português.
/// Fica aqui, e não num pacote, para caber na atualização pequena.
class TextosEmPortugues extends DefaultMaterialLocalizations {
  const TextosEmPortugues();

  static const delegate = _Delegate();

  @override
  String get backButtonTooltip => 'Voltar';
  @override
  String get clearButtonTooltip => 'Limpar';
  @override
  String get closeButtonTooltip => 'Fechar';
  @override
  String get deleteButtonTooltip => 'Apagar';
  @override
  String get moreButtonTooltip => 'Mais';
  @override
  String get showMenuTooltip => 'Abrir menu';
  @override
  String get popupMenuLabel => 'Menu';
  @override
  String get dialogLabel => 'Janela';
  @override
  String get alertDialogLabel => 'Aviso';
  @override
  String get scrimLabel => 'Fundo';
  @override
  String get bottomSheetLabel => 'Painel';
  @override
  String scrimOnTapHint(String modalRouteContentName) => 'Fechar $modalRouteContentName';
  @override
  String get modalBarrierDismissLabel => 'Fechar';
  @override
  String get menuDismissLabel => 'Fechar menu';
  @override
  String get cancelButtonLabel => 'Cancelar';
  @override
  String get closeButtonLabel => 'Fechar';
  @override
  String get continueButtonLabel => 'Continuar';
  @override
  String get copyButtonLabel => 'Copiar';
  @override
  String get cutButtonLabel => 'Recortar';
  @override
  String get pasteButtonLabel => 'Colar';
  @override
  String get selectAllButtonLabel => 'Selecionar tudo';
  @override
  String get scanTextButtonLabel => 'Ler texto da câmera';
  @override
  String get lookUpButtonLabel => 'Procurar';
  @override
  String get searchWebButtonLabel => 'Procurar na internet';
  @override
  String get shareButtonLabel => 'Compartilhar';
  @override
  String get viewLicensesButtonLabel => 'Ver licenças';
  @override
  String get licensesPageTitle => 'Licenças';
  @override
  String licensesPackageDetailText(int licenseCount) => switch (licenseCount) {
    0 => 'Nenhuma licença',
    1 => '1 licença',
    _ => '$licenseCount licenças',
  };
  @override
  String tabLabel({required int tabIndex, required int tabCount}) => 'Aba $tabIndex de $tabCount';
}

class _Delegate extends LocalizationsDelegate<MaterialLocalizations> {
  const _Delegate();

  @override
  bool isSupported(Locale locale) => true;
  @override
  Future<MaterialLocalizations> load(Locale locale) => SynchronousFuture(const TextosEmPortugues());
  @override
  bool shouldReload(_Delegate old) => false;
}
