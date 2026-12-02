import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/models/cnh.dart';
import '../../data/repositories/participant_repository.dart';
import '../../data/services/connectivity_service.dart';
import '../core/date_input_formatter.dart';
import '../core/form_factor.dart';
import '../core/theme/app_colors.dart';
import '../core/theme/app_icons.dart';
import '../core/theme/app_spacing.dart';
import '../core/theme/app_typography.dart';
import '../core/widgets/admin_dialog.dart';
import '../core/widgets/app_buttons.dart';
import '../core/widgets/app_footer_bar.dart';
import '../core/widgets/app_select_field.dart';
import '../core/widgets/app_text_field.dart';
import '../core/widgets/app_top_bar.dart';
import '../core/widgets/connectivity_banner.dart';
import '../core/widgets/inline_notice.dart';
import '../core/widgets/skeleton.dart';
import '../core/widgets/sync_status_indicator.dart';
import 'edit_participant_viewmodel.dart';

/// "Editar participante" (01/12/2026), só para ADMIN: corrige nome, e-mail e
/// CNH de quem já está inscrito — a inscrição pública às vezes chega com a
/// validade da CNH errada. Aberta pelo ⋮ do card do participante. Só online.
///
/// Fecha devolvendo `true` quando o servidor gravou, e o aviso ("Dados
/// atualizados…") sai daqui mesmo, no `ScaffoldMessenger` do app, que continua
/// na tela de baixo. O CPF só aparece, mascarado.
class EditParticipantScreen extends StatefulWidget {
  const EditParticipantScreen({
    super.key,
    required this.sessionId,
    required this.participantId,
  });

  final String sessionId;
  final String participantId;

  @override
  State<EditParticipantScreen> createState() => _EditParticipantScreenState();
}

class _EditParticipantScreenState extends State<EditParticipantScreen> {
  late final EditParticipantViewModel _viewModel = EditParticipantViewModel(
    participantId: widget.participantId,
    participantRepository: context.read<ParticipantRepository>(),
    connectivity: context.read<ConnectivityService>(),
  )..init();

  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _cnhExpirationController = TextEditingController();
  final FocusNode _emailFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    _viewModel.addListener(_syncFields);
    _emailFocus.addListener(_onEmailFocusChange);
  }

  @override
  void dispose() {
    _viewModel.removeListener(_syncFields);
    _emailFocus.removeListener(_onEmailFocusChange);
    _viewModel.dispose();
    _nameController.dispose();
    _emailController.dispose();
    _cnhExpirationController.dispose();
    _emailFocus.dispose();
    super.dispose();
  }

  /// Leva para os campos o que a ViewModel carregou do cache. O que o admin
  /// digita já chega igual, e aí nada é reescrito (o cursor fica onde está).
  void _syncFields() {
    if (_nameController.text != _viewModel.name) {
      _nameController.text = _viewModel.name;
    }
    if (_emailController.text != _viewModel.email) {
      _emailController.text = _viewModel.email;
    }
    if (_cnhExpirationController.text != _viewModel.cnhExpirationText) {
      _cnhExpirationController.text = _viewModel.cnhExpirationText;
    }
  }

  /// O erro do e-mail só aparece depois que o admin sai do campo.
  void _onEmailFocusChange() => setState(() {});

  bool get _showEmailError => !_emailFocus.hasFocus && !_viewModel.isEmailValid;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _viewModel,
      builder: (context, _) => _buildScaffold(context),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    final isOffline = context.watch<ConnectivityService>().isOffline;
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;

    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: context.isTablet
          ? _buildDialog(isOffline, keyboardOpen)
          : _buildPage(isOffline, keyboardOpen),
    );
  }

  static const String _offlineBanner =
      'Sem conexão — editar participante precisa de internet.';

  Widget _buildPage(bool isOffline, bool keyboardOpen) {
    return Scaffold(
      backgroundColor: AppColors.surface,
      body: SafeArea(
        child: Column(
          children: [
            const AppTopBar(
              title: 'Editar participante',
              leadingIcon: AppIcons.close,
              leadingIconSize: 26,
              leadingTooltip: 'Fechar',
              trailing: SyncStatusIndicator(),
            ),
            ConnectivityBanner(isOffline: isOffline, message: _offlineBanner),
            Expanded(child: _buildBody()),
            if (!_viewModel.isLoading && !_viewModel.notFound)
              _buildFooter(isOffline, keyboardOpen),
          ],
        ),
      ),
    );
  }

  Widget _buildDialog(bool isOffline, bool keyboardOpen) {
    return AdminDialogFrame(
      title: 'Editar participante',
      subtitle: _viewModel.isLoading ? '' : _viewModel.name,
      onClose: _close,
      banner: ConnectivityBanner(isOffline: isOffline, message: _offlineBanner),
      body: _buildBody(),
      footer: _viewModel.isLoading || _viewModel.notFound
          ? null
          : _buildDialogFooter(isOffline, keyboardOpen),
    );
  }

  Widget _buildBody() {
    if (_viewModel.isLoading) return _buildSkeleton();
    if (_viewModel.notFound) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.xl),
        child: InlineNotice(
          icon: AppIcons.profile,
          message: 'Este participante não está neste aparelho. Atualize a '
              'lista e tente de novo.',
        ),
      );
    }

    final form = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _viewModel.maskedCpf,
          key: const Key('cpf-mascarado'),
          style: AppTypography.code,
        ),
        const SizedBox(height: AppSpacing.xs),
        Text('O CPF não pode ser alterado.', style: AppTypography.meta),
        const SizedBox(height: AppSpacing.lg + 2),
        _buildNameField(),
        const SizedBox(height: AppSpacing.lg + 2),
        _buildEmailField(),
        const SizedBox(height: AppSpacing.lg + 2),
        _buildCnhCategoryField(),
        const SizedBox(height: AppSpacing.lg + 2),
        _buildCnhExpirationField(),
      ],
    );

    final padding = context.isTablet
        ? const EdgeInsets.symmetric(
            horizontal: AppSpacing.xxl,
            vertical: AppSpacing.xl,
          )
        : const EdgeInsets.all(AppSpacing.xl);
    return ListView(
      shrinkWrap: context.isTablet,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: padding,
      children: [form],
    );
  }

  bool get _fieldsEnabled => !_viewModel.isSaving;

  Widget _buildNameField() {
    return AppTextField(
      key: const Key('campo-nome'),
      label: 'Nome completo',
      controller: _nameController,
      icon: AppIcons.profile,
      textCapitalization: TextCapitalization.words,
      textInputAction: TextInputAction.next,
      enabled: _fieldsEnabled,
      onChanged: _viewModel.setName,
    );
  }

  Widget _buildEmailField() {
    return AppTextField(
      key: const Key('campo-email'),
      label: 'E-mail',
      labelTrailing: 'opcional',
      controller: _emailController,
      focusNode: _emailFocus,
      icon: AppIcons.email,
      hintText: 'para enviar o certificado',
      keyboardType: TextInputType.emailAddress,
      textInputAction: TextInputAction.next,
      enabled: _fieldsEnabled,
      errorText: _showEmailError ? 'E-mail inválido.' : null,
      onChanged: _viewModel.setEmail,
    );
  }

  Widget _buildCnhCategoryField() {
    return AppSelectField<String>(
      key: const Key('campo-cnh-categoria'),
      label: 'Categoria da CNH',
      hintText: 'Selecione',
      value: _viewModel.cnhCategory,
      options: cnhCategories,
      optionLabel: (category) => category,
      enabled: _fieldsEnabled,
      onChanged: _viewModel.setCnhCategory,
    );
  }

  Widget _buildCnhExpirationField() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextField(
          key: const Key('campo-cnh-vencimento'),
          label: 'Vencimento da CNH',
          controller: _cnhExpirationController,
          hintText: 'dd/mm/aaaa',
          mono: true,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.done,
          inputFormatters: const [DateInputFormatter()],
          enabled: _fieldsEnabled,
          errorText: _viewModel.cnhExpirationError,
          onChanged: _viewModel.setCnhExpiration,
        ),
        // Vencida é aceita (o erro de digitação é o motivo da tela): só avisa,
        // sem a borda de erro do campo.
        if (_viewModel.cnhExpired) ...[
          const SizedBox(height: AppSpacing.xs + 2),
          Text(
            'CNH vencida.',
            style: AppTypography.meta.copyWith(color: AppColors.dangerInk),
          ),
        ],
      ],
    );
  }

  Widget _buildFooter(bool isOffline, bool keyboardOpen) {
    final canSave = _viewModel.canSave && !isOffline;
    final error = _viewModel.errorMessage;

    return AppFooterBar(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (error != null && !keyboardOpen) ...[
            InlineNotice(
              icon: AppIcons.needsReview,
              message: error,
              tone: NoticeTone.danger,
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          AppCtaButton(
            label: 'Salvar',
            icon: AppIcons.check,
            size: AppCtaSize.large,
            isLoading: _viewModel.isSaving,
            onPressed: canSave ? _save : null,
          ),
        ],
      ),
    );
  }

  Widget _buildDialogFooter(bool isOffline, bool keyboardOpen) {
    final canSave = _viewModel.canSave && !isOffline;
    final error = _viewModel.errorMessage;

    return AdminDialogFooter(
      notice: error != null && !keyboardOpen
          ? InlineNotice(
              icon: AppIcons.needsReview,
              message: error,
              tone: NoticeTone.danger,
            )
          : null,
      secondary: AppTextButton(
        label: 'Cancelar',
        alignStart: true,
        onPressed: _viewModel.isSaving ? null : _close,
      ),
      primary: AppCtaButton(
        label: 'Salvar',
        icon: AppIcons.check,
        size: AppCtaSize.dialog,
        fullWidth: false,
        isLoading: _viewModel.isSaving,
        onPressed: canSave ? _save : null,
      ),
    );
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    final saved = await _viewModel.save();
    if (!saved || !mounted) return;

    final message = _viewModel.documentsCleared
        ? 'Dados atualizados. Certificado e relatório apagados; gere de novo '
            'no painel.'
        : 'Dados atualizados.';
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
    Navigator.of(context).pop(true);
  }

  /// O X, o voltar do Android e o gesto de voltar. Com algo alterado, pergunta
  /// antes de descartar.
  Future<void> _close() async {
    if (_viewModel.isSaving) return;
    if (_viewModel.hasChanges && !await _confirmDiscard()) return;
    if (mounted) Navigator.of(context).pop(false);
  }

  Future<bool> _confirmDiscard() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Descartar as alterações?'),
        content: const Text('Os dados do participante ainda não foram salvos.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Continuar editando'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.dangerInk),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Descartar'),
          ),
        ],
      ),
    );
    return discard == true;
  }

  Widget _buildSkeleton() {
    return const Padding(
      padding: EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SkeletonBox(height: 56),
          SizedBox(height: AppSpacing.lg),
          SkeletonBox(height: 56),
          SizedBox(height: AppSpacing.lg),
          SkeletonBox(height: 56),
        ],
      ),
    );
  }
}
