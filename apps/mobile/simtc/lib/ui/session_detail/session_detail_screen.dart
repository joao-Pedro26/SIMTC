import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../data/models/session_participant.dart';
import '../../data/models/training_session.dart';
import '../../data/repositories/assessment_repository.dart';
import '../../data/repositories/auth_repository.dart';
import '../../data/repositories/participant_repository.dart';
import '../../data/repositories/session_consultant_repository.dart';
import '../../data/repositories/session_repository.dart';
import '../../data/services/connectivity_service.dart';
import '../../data/services/local/app_database.dart' show OfflineAssignment;
import '../../router.dart';
import '../core/cnh_labels.dart';
import '../core/date_labels.dart';
import '../core/form_factor.dart';
import '../core/open_once.dart';
import '../core/text_scale.dart';
import '../core/theme/app_colors.dart';
import '../core/theme/app_icons.dart';
import '../core/theme/app_spacing.dart';
import '../core/theme/app_typography.dart';
import '../core/transient_message.dart';
import '../core/widgets/app_buttons.dart';
import '../core/widgets/app_search_field.dart';
import '../core/widgets/app_spinner.dart';
import '../core/widgets/app_top_bar.dart';
import '../core/widgets/confirm_dialog.dart';
import '../core/widgets/company_logo.dart';
import '../core/widgets/connectivity_banner.dart';
import '../core/widgets/filter_chip_bar.dart';
import '../core/widgets/inline_notice.dart';
import '../core/widgets/skeleton.dart';
import '../core/widgets/status_chip.dart';
import '../core/widgets/sync_status_indicator.dart';
import '../sessions/session_status_style.dart';
import '../sync/sync_queue_labels.dart';
import 'participant_filter.dart';
import 'participant_row.dart';
import 'reveal_flash.dart';
import 'session_detail_viewmodel.dart';

/// Tela 1.4 — detalhe da sessão, com a lista de participantes.
///
/// No tablet, o recuo das laterais passa de 16/20 para 24 (quadros "4c" e
/// "4e"). Em paisagem a tela é o painel da direita, ao lado da lista
/// ([embedded]): sem a barra de topo, com as ações do ADMIN na linha da
/// empresa e o progresso à direita (quadros "4c" e "4d").
class SessionDetailScreen extends StatefulWidget {
  const SessionDetailScreen({
    super.key,
    required this.sessionId,
    this.embedded = false,
    this.onBack,
    this.revealParticipantId,
  });

  final String sessionId;

  /// Painel ao lado da lista (tablet em paisagem).
  final bool embedded;

  /// O voltar da barra de topo. Sem ele, desempilha a tela.
  final VoidCallback? onBack;

  /// Participante tocado na aba Sincronizar: a lista rola até ele e a linha
  /// pisca.
  final String? revealParticipantId;

  @override
  State<SessionDetailScreen> createState() => _SessionDetailScreenState();
}

class _SessionDetailScreenState extends State<SessionDetailScreen> {
  /// Quantas vezes a rolagem pula em direção à linha antes de desistir.
  static const int _maxRevealJumps = 12;

  late final SessionDetailViewModel _viewModel = SessionDetailViewModel(
    sessionId: widget.sessionId,
    sessionRepository: context.read<SessionRepository>(),
    participantRepository: context.read<ParticipantRepository>(),
    assessmentRepository: context.read<AssessmentRepository>(),
    consultantRepository: context.read<SessionConsultantRepository>(),
    connectivity: context.read<ConnectivityService>(),
    currentUser: context.read<AuthRepository>().currentUser,
  )..init();

  final ScrollController _scroll = ScrollController();

  /// Uma chave por linha, para achar a linha construída e rolar até ela.
  final Map<String, GlobalKey> _rowKeys = {};

  /// Participante que ainda falta mostrar; some assim que a lista chega nele
  /// (ou se ele não está mais no aparelho).
  String? _pendingReveal;

  /// A linha de [_flashId] pisca cada vez que [_flashSerial] muda.
  String? _flashId;
  int _flashSerial = 0;

  @override
  void initState() {
    super.initState();
    _pendingReveal = widget.revealParticipantId;
    _viewModel.addListener(_showMessageWhenItArrives);
  }

  @override
  void didUpdateWidget(SessionDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // No tablet, o mesmo detalhe pode receber outro participante para mostrar.
    final reveal = widget.revealParticipantId;
    if (reveal != null && reveal != oldWidget.revealParticipantId) {
      _pendingReveal = reveal;
    }
  }

  @override
  void dispose() {
    _viewModel.removeListener(_showMessageWhenItArrives);
    _viewModel.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Mesmo padrão da Home: o aviso é passageiro, a lista continua válida (ver
  /// `showTransientMessage`).
  void _showMessageWhenItArrives() {
    final message = _viewModel.message;
    if (message == null) return;
    _viewModel.clearMessage();
    showTransientMessage(this, message);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _viewModel,
      builder: (context, _) {
        _maybeReveal();
        return _buildScaffold(context);
      },
    );
  }

  /// Quando a lista carrega, pede a rolagem até o participante, uma vez, no
  /// próximo quadro (a rolagem não pode mexer no meio do build).
  void _maybeReveal() {
    final id = _pendingReveal;
    if (id == null || _viewModel.isLoading) return;
    _pendingReveal = null;
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(id));
  }

  Future<void> _reveal(String id) async {
    if (!mounted) return;
    // A linha pode estar fora do chip ou da busca: mostra todos antes.
    if (_viewModel.isSearching || _viewModel.filter != ParticipantFilter.todos) {
      _viewModel.closeSearch();
      _viewModel.setFilter(ParticipantFilter.todos);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    if (!_viewModel.visibleParticipants.any((p) => p.id == id)) return;

    final reached = await _scrollToRow(id);
    if (!mounted || !reached) return;
    setState(() {
      _flashId = id;
      _flashSerial++;
    });
  }

  /// A lista só constrói as linhas perto da tela. Para as outras, pula para
  /// uma estimativa e tenta de novo a cada quadro; achada a linha, ela fica à
  /// vista. Devolve falso se não chegou.
  Future<bool> _scrollToRow(String id) async {
    for (var attempt = 0; attempt < _maxRevealJumps; attempt++) {
      if (!mounted || !_scroll.hasClients) return false;

      final rowContext = _rowKeys[id]?.currentContext;
      if (rowContext != null && rowContext.mounted) {
        await Scrollable.ensureVisible(
          rowContext,
          alignment: 0.3,
          duration: const Duration(milliseconds: 300),
        );
        return true;
      }

      final visible = _viewModel.visibleParticipants;
      final estimate = _estimateRowOffset(
        visible,
        visible.indexWhere((p) => p.id == id),
      );
      if (estimate == null) return false;

      final position = _scroll.position;
      _scroll.jumpTo(
        estimate
            .clamp(position.minScrollExtent, position.maxScrollExtent)
            .toDouble(),
      );
      await WidgetsBinding.instance.endOfFrame;
    }
    return false;
  }

  /// Onde fica a linha de [index]: a rolagem que deixa a linha construída mais
  /// acima no topo, mais a altura média das linhas já desenhadas, vezes a
  /// distância entre as duas. Nulo se não há linha construída nenhuma.
  double? _estimateRowOffset(List<SessionParticipant> visible, int index) {
    if (index < 0) return null;

    double? anchorOffset;
    int? anchorIndex;
    var totalHeight = 0.0;
    var built = 0;
    for (var i = 0; i < visible.length; i++) {
      final rowContext = _rowKeys[visible[i].id]?.currentContext;
      if (rowContext == null) continue;
      final box = rowContext.findRenderObject() as RenderBox;
      totalHeight += box.size.height;
      built++;
      anchorIndex ??= i;
      anchorOffset ??=
          RenderAbstractViewport.of(box).getOffsetToReveal(box, 0).offset;
    }
    if (anchorIndex == null || anchorOffset == null) return null;

    return anchorOffset + (index - anchorIndex) * (totalHeight / built);
  }

  /// Recuo das laterais da lista: 20 no celular, 24 no tablet.
  double get _inset => context.isTablet ? AppSpacing.xxl : AppSpacing.xl;

  Widget _buildScaffold(BuildContext context) {
    final isOffline = context.watch<ConnectivityService>().isOffline;

    // No celular, o voltar (o do Android e a seta da barra) fecha a busca
    // antes de sair da tela. No tablet o detalhe é um painel do lado a lado,
    // e o voltar segue fechando a sessão.
    return PopScope(
      canPop: context.isTablet || !_viewModel.isSearching,
      onPopInvokedWithResult: (didPop, _) {
        // No tablet, o lado a lado também bloqueia o voltar, e o Flutter
        // chama todas as `PopScope` da rota: sem a guarda, a busca do
        // detalhe seria apagada junto com a sessão.
        if (!didPop && !context.isTablet && _viewModel.isSearching) {
          _viewModel.closeSearch();
        }
      },
      child: _buildPage(context, isOffline),
    );
  }

  Widget _buildPage(BuildContext context, bool isOffline) {
    return Scaffold(
      backgroundColor: AppColors.surface,
      body: SafeArea(
        child: Column(
          children: [
            if (!widget.embedded)
              AppTopBar(
                title: 'Detalhe da sessão',
                onBack: widget.onBack,
                actions: [
                  if (_viewModel.isAdmin) ..._buildAdminActions(isOffline),
                ],
                trailing: SyncStatusIndicator(
                  onTap: () => context.go(AppRoutes.sync),
                ),
              ),
            ConnectivityBanner(
              isOffline: isOffline,
              message: offlineDataMessage(
                _viewModel.session?.participantsSyncedAt,
              ),
            ),
            Expanded(child: _buildBody(isOffline)),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildAdminActions(bool isOffline) {
    return [
      AppIconAction(
        icon: AppIcons.edit,
        tooltip: 'Editar dados do treinamento',
        highlighted: _openAdmin == _AdminScreen.edit,
        onPressed: _adminActionsEnabled(isOffline) ? _openEdit : null,
      ),
      // Sempre ligado: sem conexão ou com a sessão encerrada, a tela de lá
      // abre só para leitura.
      AppIconAction(
        icon: AppIcons.consultants,
        tooltip: 'Consultores da sessão',
        highlighted: _openAdmin == _AdminScreen.consultants,
        onPressed: _openConsultants,
      ),
    ];
  }

  /// A tela de admin aberta a partir deste detalhe. No tablet, ela é uma
  /// janela por cima, e o botão que a abriu fica marcado (quadros "4l", "4m"
  /// e "4n").
  _AdminScreen? _openAdmin;

  Future<T?> _pushAdmin<T>(_AdminScreen screen, String location) async {
    // No celular, a tela de admin cobre o detalhe: não há o que marcar.
    if (context.isTablet) setState(() => _openAdmin = screen);
    try {
      return await context.push<T>(location);
    } finally {
      if (mounted) setState(() => _openAdmin = null);
    }
  }

  /// As ações de ADMIN (canvas "1f") precisam de conexão e de uma sessão
  /// que ainda aceite mudanças. Sem isso, continuam à vista, apagadas — e o
  /// aviso da lista diz o motivo.
  bool _adminActionsEnabled(bool isOffline) =>
      _viewModel.adminActionsAllowed && !isOffline;

  /// Salvou lá: baixa a sessão de novo, para ficar com o estado oficial do
  /// servidor. (Se a sessão foi cancelada, a tela de lá já levou o ADMIN para
  /// a lista, e este detalhe nem existe mais.)
  Future<void> _openEdit() async {
    final saved = await _pushAdmin<bool>(
      _AdminScreen.edit,
      AppRoutes.sessionEdit(widget.sessionId),
    );
    if (saved == true && mounted) unawaited(_viewModel.refresh());
  }

  /// Quem entra ou sai por lá muda o cache, e este detalhe lê do cache: não
  /// há o que fazer na volta.
  Future<void> _openConsultants() async {
    await _pushAdmin<Object?>(
      _AdminScreen.consultants,
      AppRoutes.sessionConsultants(widget.sessionId),
    );
  }

  /// Entrou gente lá: a linha nova já está no cache, e baixar de novo acerta
  /// os contadores.
  Future<void> _openAddParticipant() async {
    final added = await _pushAdmin<bool>(
      _AdminScreen.addParticipant,
      AppRoutes.addParticipant(widget.sessionId),
    );
    if (added == true && mounted) unawaited(_viewModel.refresh());
  }

  Widget _buildBody(bool isOffline) {
    if (_viewModel.isLoading) return _buildSkeleton();

    final session = _viewModel.session;
    if (session == null) return _buildMissingSession();

    // Com a fonte do sistema grande, o cabeçalho e os filtros rolam junto
    // com a lista: fixos, ocupariam a maior parte da tela (Fase 8C).
    if (context.isLargeText) {
      return _buildParticipantList(
        session,
        isOffline,
        leading: [_buildSessionHeader(session, isOffline), _buildFilters()],
      );
    }

    // Cabeçalho e chips fixos, lista rolando embaixo — como no canvas.
    return Column(
      children: [
        _buildSessionHeader(session, isOffline),
        _buildFilters(),
        Expanded(child: _buildParticipantList(session, isOffline)),
      ],
    );
  }

  /// Tablet: 16 em cima, 18 embaixo, 24 dos lados e 14 entre as partes; no
  /// celular, 14/16/16 e 12.
  Widget _buildSessionHeader(TrainingSession session, bool isOffline) {
    final notes = session.notes?.trim() ?? '';
    final progress = _viewModel.progress;
    final tablet = context.isTablet;
    final gap = tablet ? AppSpacing.md + 2 : AppSpacing.md;
    // Em paisagem o progresso sai da pilha e vai para a direita (do nome da
    // empresa, ou da linha de local e data quando há as ações do ADMIN).
    final inlineProgress = widget.embedded && progress.fraction != null;

    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      padding: tablet
          ? const EdgeInsets.fromLTRB(
              AppSpacing.xxl,
              AppSpacing.lg,
              AppSpacing.xxl,
              AppSpacing.lg + 2,
            )
          : const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.md + 2,
              AppSpacing.lg,
              AppSpacing.lg,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildCompanyRow(
            session,
            isOffline,
            trailingProgress: inlineProgress && !_viewModel.isAdmin,
          ),
          SizedBox(height: gap),
          _buildMetaRow(
            session,
            trailingProgress: inlineProgress && _viewModel.isAdmin,
          ),
          if (notes.isNotEmpty) ...[
            SizedBox(height: gap),
            InlineNotice(icon: AppIcons.notes, message: notes),
          ],
          if (progress.fraction != null && !inlineProgress) ...[
            SizedBox(height: gap),
            _buildProgress(progress),
          ],
          if (_viewModel.canStartSession) ...[
            SizedBox(height: gap),
            _buildStartButton(isOffline),
          ],
        ],
      ),
    );
  }

  /// O progresso de 240 de largura do painel em paisagem.
  static const double _inlineProgressWidth = 240;

  Widget _buildCompanyRow(
    TrainingSession session,
    bool isOffline, {
    required bool trailingProgress,
  }) {
    final tablet = context.isTablet;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        tablet
            ? CompanyLogo.headerLarge(
                companyName: session.companyName,
                url: session.companyLogoUrl,
              )
            : CompanyLogo.header(
                companyName: session.companyName,
                url: session.companyLogoUrl,
              ),
        SizedBox(width: tablet ? AppSpacing.md + 2 : AppSpacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                session.companyName,
                style: tablet
                    ? AppTypography.detailTitleTablet
                    : AppTypography.detailTitle,
              ),
              SizedBox(height: tablet ? AppSpacing.xs : AppSpacing.xxs + 1),
              Text(
                session.courseName,
                style: tablet
                    ? AppTypography.detailCourseTablet
                    : AppTypography.body,
              ),
            ],
          ),
        ),
        if (widget.embedded && _viewModel.isAdmin) ...[
          const SizedBox(width: AppSpacing.md + 2),
          ..._buildAdminActions(isOffline),
        ],
        if (trailingProgress) ...[
          const SizedBox(width: AppSpacing.md + 2),
          SizedBox(
            width: _inlineProgressWidth,
            child: _buildProgress(_viewModel.progress, short: true),
          ),
        ],
      ],
    );
  }

  Widget _buildMetaRow(TrainingSession session, {required bool trailingProgress}) {
    final wrap = _buildMetaWrap(session);
    if (!trailingProgress) return wrap;

    return Row(
      children: [
        Expanded(child: wrap),
        const SizedBox(width: AppSpacing.lg),
        SizedBox(
          width: _inlineProgressWidth,
          child: _buildProgress(_viewModel.progress, short: true),
        ),
      ],
    );
  }

  Widget _buildMetaWrap(TrainingSession session) {
    final date = session.date;
    final consultants = _viewModel.consultantsLabel;

    return Wrap(
      spacing: AppSpacing.lg,
      runSpacing: AppSpacing.sm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _buildMetaItem(AppIcons.place, '${session.city}/${session.state}'),
        _buildMetaItem(
          AppIcons.event,
          date == null ? 'Sem data' : dayMonthYearLabel(date),
        ),
        if (consultants != null)
          _buildMetaItem(AppIcons.consultantCount, consultants),
        StatusChip(
          label: session.status.label,
          icon: session.status.icon,
          tone: session.status.tone,
        ),
      ],
    );
  }

  Widget _buildMetaItem(IconData icon, String text) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 17, color: AppColors.text3),
        const SizedBox(width: AppSpacing.xs + 1),
        Text(text, style: AppTypography.optionLabel),
      ],
    );
  }

  Widget _buildProgress(ParticipantProgress progress, {bool short = false}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                short ? progress.shortLabel : progress.label,
                style: AppTypography.progressLabel,
              ),
            ),
            Text(
              progress.percentLabel,
              style: AppTypography.meta.copyWith(
                fontWeight: FontWeight.w600,
                color: AppColors.primaryDark,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs + 2),
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: LinearProgressIndicator(
            value: progress.fraction,
            minHeight: 6,
            backgroundColor: AppColors.border,
            valueColor: const AlwaysStoppedAnimation<Color>(AppColors.primary),
          ),
        ),
      ],
    );
  }

  /// Não está no canvas: entrou com a regra do web de só avaliar com a sessão
  /// em andamento (decisão de 23/09/2026) — sem ele, o consultor em campo
  /// ficaria travado numa sessão que ninguém iniciou no painel.
  Widget _buildStartButton(bool isOffline) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppPrimaryButton(
          label: 'Iniciar sessão',
          icon: AppIcons.startSession,
          isLoading: _viewModel.isStarting,
          onPressed: isOffline ? null : _confirmStart,
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          isOffline
              ? 'Iniciar a sessão precisa de conexão.'
              : 'Inicie a sessão para atribuir e avaliar participantes.',
          style: AppTypography.meta,
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Future<void> _confirmStart() async {
    final confirmed = await showConfirmDialog(
      context,
      title: 'Iniciar a sessão?',
      message: 'Com a sessão em andamento, os consultores podem atribuir e avaliar '
          'participantes. O painel web passa a mostrá-la como "Em andamento".',
      confirmLabel: 'Iniciar',
      destructive: false,
    );
    if (confirmed && mounted) await _viewModel.startSession();
  }

  /// A barra dos filtros, com a lupa na ponta direita (quadros "1e" e "1f").
  /// Com a busca aberta, o campo toma o lugar dela, na mesma altura: 54, os
  /// 34 de um chip mais 10 em cima e embaixo.
  Widget _buildFilters() {
    return Container(
      key: const Key('participants-filter-bar'),
      alignment: Alignment.centerLeft,
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: _viewModel.isSearching ? _buildSearchField() : _buildChips(),
    );
  }

  /// Os 3 que sobram dos 54 da barra em volta do campo de 48.
  static const double _searchBarPadding = AppSpacing.xs - 1;

  Widget _buildChips() {
    final counts = _viewModel.counts;

    return Row(
      children: [
        Expanded(
          child: FilterChipBar(
            items: [
              for (final filter in ParticipantFilter.values)
                FilterChipData(label: filter.label, count: counts[filter]),
            ],
            selectedIndex: ParticipantFilter.values.indexOf(_viewModel.filter),
            onSelect: (index) =>
                _viewModel.setFilter(ParticipantFilter.values[index]),
            horizontalPadding: _inset,
          ),
        ),
        // O ícone, e não o alvo de toque, fica alinhado com a margem.
        Padding(
          padding: EdgeInsets.only(right: _inset - AppSpacing.md),
          child: AppSearchButton(
            iconSize: AppSearchButton.filtersIconSize,
            onPressed: _viewModel.openSearch,
          ),
        ),
      ],
    );
  }

  Widget _buildSearchField() {
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: _inset,
        vertical: _searchBarPadding,
      ),
      child: AppSearchField(
        hintText: 'Buscar por nome ou CPF',
        initialText: _viewModel.searchQuery,
        onChanged: _viewModel.setSearchQuery,
        onClose: _viewModel.closeSearch,
      ),
    );
  }

  /// [leading] vem antes de tudo, dentro da rolagem: o cabeçalho e os
  /// filtros, com a fonte do sistema grande.
  Widget _buildParticipantList(
    TrainingSession session,
    bool isOffline, {
    List<Widget> leading = const [],
  }) {
    final notice = _buildNotice(session, isOffline);
    final visible = _viewModel.visibleParticipants;

    return RefreshIndicator(
      color: AppColors.primary,
      onRefresh: _viewModel.refresh,
      child: ListView(
        controller: _scroll,
        // Explícito pelo mesmo motivo da Home: puxar para atualizar precisa
        // funcionar mesmo quando a lista é mais curta que a tela.
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: AppSpacing.huge),
        children: [
          ...leading,
          if (notice != null)
            Padding(
              padding: EdgeInsets.fromLTRB(_inset, AppSpacing.md, _inset, 0),
              child: notice,
            ),
          for (final refused in _viewModel.refusedAssignments)
            _buildRefusedNotice(refused),
          _buildListHeader(isOffline),
          if (visible.isEmpty)
            _buildEmpty()
          else
            for (final participant in visible)
              _buildParticipant(participant, isOffline),
          // Anunciada quando muda, enquanto se digita (Fase 8C).
          if (_viewModel.searchCountLabel case final label?)
            Padding(
              padding: EdgeInsets.fromLTRB(_inset, AppSpacing.md, _inset, 0),
              child: Semantics(
                liveRegion: true,
                child: Text(label, style: AppTypography.meta),
              ),
            ),
        ],
      ),
    );
  }

  /// Reserva feita sem internet que o servidor recusou: o motivo e o "OK" que
  /// apaga a reserva do aparelho. Um aviso por reserva, fixo até o "OK".
  Widget _buildRefusedNotice(OfflineAssignment refused) {
    return Padding(
      key: ValueKey('recusada-${refused.participantId}'),
      padding: EdgeInsets.fromLTRB(_inset, AppSpacing.md, _inset, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            liveRegion: true,
            child: InlineNotice(
              icon: AppIcons.needsReview,
              tone: NoticeTone.danger,
              message: assignmentRefusedNotice(refused),
            ),
          ),
          AppTextButton(
            label: 'OK',
            alignStart: true,
            onPressed: () =>
                _viewModel.dismissRefusedAssignment(refused.participantId),
          ),
        ],
      ),
    );
  }

  /// Um aviso por vez, o mais importante primeiro: sem dados baixados, nada
  /// mais importa; depois, por que ninguém pode ser atribuído agora.
  Widget? _buildNotice(TrainingSession session, bool isOffline) {
    // Com conexão, a descida falhou de fato: o motivo e o "Tentar de novo"
    // (Fase 8C).
    if (_viewModel.downloadFailed && !isOffline) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const InlineNotice(
            icon: AppIcons.noSignal,
            tone: NoticeTone.warning,
            message: 'Não foi possível baixar os participantes desta sessão.',
          ),
          const SizedBox(height: AppSpacing.md),
          AppSecondaryButton(
            label: 'Tentar novamente',
            icon: AppIcons.retry,
            onPressed: _viewModel.refresh,
          ),
        ],
      );
    }

    if (_viewModel.neverDownloaded) {
      return const InlineNotice(
        icon: AppIcons.noSignal,
        tone: NoticeTone.warning,
        message: 'Os participantes desta sessão ainda não foram baixados. '
            'Puxe para atualizar quando houver conexão.',
      );
    }

    // ADMIN sem conexão, numa sessão que ainda aceita mudanças: o aviso do
    // canvas "1f". O "Atribuir a mim" segue valendo offline (reserva local).
    if (isOffline && _viewModel.adminActionsAllowed) {
      return const InlineNotice(
        icon: AppIcons.offline,
        tone: NoticeTone.warning,
        message: 'Ações administrativas precisam de conexão. A avaliação '
            'continua funcionando offline.',
      );
    }

    // O ADMIN vê o lápis e o adicionar apagados: o aviso diz por quê.
    final lockedForAdmin = _viewModel.isAdmin
        ? ', e os dados não podem mais ser alterados.'
        : '.';

    switch (session.status) {
      case SessionStatus.planejado:
        // Quem pode iniciar já tem o botão e a explicação no cabeçalho.
        if (_viewModel.canStartSession) return null;
        return const InlineNotice(
          icon: AppIcons.pending,
          message: 'Aguardando o responsável iniciar a sessão para atribuir '
              'e avaliar participantes.',
        );
      case SessionStatus.concluido:
        return InlineNotice(
          icon: AppIcons.approved,
          message: 'Sessão concluída: os participantes ficam só para consulta'
              '$lockedForAdmin',
        );
      case SessionStatus.cancelado:
        return InlineNotice(
          icon: AppIcons.needsReview,
          message: 'Sessão cancelada: os participantes ficam só para consulta'
              '$lockedForAdmin',
        );
      case SessionStatus.emAndamento:
        if (!_viewModel.hasConsultantProfile) {
          return const InlineNotice(
            icon: AppIcons.profile,
            tone: NoticeTone.warning,
            message: 'Seu usuário não tem perfil de consultor: dá para '
                'acompanhar a sessão, mas não avaliar.',
          );
        }
        if (isOffline && _viewModel.hasPendingToAssign) {
          return const InlineNotice(
            icon: AppIcons.offline,
            tone: NoticeTone.warning,
            message: 'Sem conexão: dá para atribuir e avaliar. A atribuição é '
                'confirmada quando a internet voltar — se outro consultor '
                'pegar a pessoa antes, ela é recusada.',
          );
        }
        return null;
    }
  }

  Widget _buildListHeader(bool isOffline) {
    final title = Semantics(
      header: true,
      child: Text('Participantes', style: AppTypography.sectionTitle),
    );
    if (!_viewModel.isAdmin) {
      return Padding(
        padding: EdgeInsets.symmetric(
          horizontal: _inset,
          vertical: AppSpacing.lg - 1,
        ),
        child: title,
      );
    }

    // ADMIN (canvas "1f"): o "adicionar participante" à direita do título. O
    // quadro desenha a linha com 62dp (15 + um alvo de 32 + 15); o alvo de 48dp
    // fecha os mesmos 62 com 7 em cima e 7 embaixo, e o ícone fica à mesma
    // distância do topo. O recuo menor à direita alinha o ícone, e não a área
    // de toque, com a margem da lista.
    return Padding(
      padding: EdgeInsets.fromLTRB(
        _inset,
        AppSpacing.sm - 1,
        _inset - AppSpacing.md,
        AppSpacing.sm - 1,
      ),
      child: Row(
        children: [
          Expanded(child: title),
          AppIconAction(
            icon: AppIcons.addParticipant,
            iconSize: 20,
            tooltip: 'Adicionar participante',
            highlighted: _openAdmin == _AdminScreen.addParticipant,
            onPressed:
                _adminActionsEnabled(isOffline) ? _openAddParticipant : null,
          ),
        ],
      ),
    );
  }

  Widget _buildEmpty() {
    final query = _viewModel.searchQuery.trim();

    // Nunca baixada: o aviso de cima já explica, e "nenhum participante"
    // seria uma afirmação que o app não tem como fazer. Só a busca diz por
    // que não acha nada (Fase 8D).
    if (_viewModel.neverDownloaded) {
      if (!_viewModel.isFiltering) return const SizedBox.shrink();
      return Padding(
        padding: EdgeInsets.fromLTRB(_inset, 0, _inset, AppSpacing.md),
        child: Semantics(
          liveRegion: true,
          child: const InlineNotice(
            icon: AppIcons.search,
            message: 'A busca procura nos participantes baixados, e os desta '
                'sessão ainda não foram baixados.',
          ),
        ),
      );
    }

    final message = !_viewModel.hasParticipants
        ? 'Nenhum participante inscrito nesta sessão.'
        : _viewModel.isFiltering
        ? 'Nenhum participante encontrado para “$query”.'
        : switch (_viewModel.filter) {
            ParticipantFilter.todos => 'Nenhum participante inscrito nesta sessão.',
            ParticipantFilter.pendentes => 'Nenhum participante pendente.',
            ParticipantFilter.meus => 'Nenhum participante com você.',
            ParticipantFilter.concluidos => 'Nenhum participante avaliado ainda.',
          };

    // Anunciada quando aparece, enquanto se digita a busca (Fase 8C).
    return Padding(
      padding: EdgeInsets.fromLTRB(_inset, 0, _inset, AppSpacing.md),
      child: Semantics(
        liveRegion: true,
        child: InlineNotice(icon: AppIcons.profile, message: message),
      ),
    );
  }

  Widget _buildParticipant(SessionParticipant participant, bool isOffline) {
    final situation = _viewModel.situationFor(participant);
    final local = _viewModel.localAssessmentFor(participant.id);
    final progress = _viewModel.localProgressFor(participant);
    final showsLocal = progress == LocalProgress.queued ||
        progress == LocalProgress.failed ||
        progress == LocalProgress.sent;
    final cnh = cnhLabel(
      participant.cnhCategory,
      participant.cnhExpiration,
      _viewModel.now,
    );

    return RevealFlash(
      key: _rowKeys.putIfAbsent(participant.id, () => GlobalKey()),
      trigger: participant.id == _flashId ? _flashSerial : 0,
      child: ParticipantRow(
        key: ValueKey('participante-${participant.id}'),
        name: participant.name,
        cnh: cnh.text,
        cnhExpired: cnh.expired,
        chip: showsLocal
            ? _buildQueueChip(progress!)
            : _buildSituationChip(participant, situation),
        // O rascunho mostra só a hora do "Iniciar avaliação": o app não tem
        // cronômetro, só registra início e fim (decisão de 30/09/2026).
        meta: showsLocal
            ? queueMetaFor(local!, _viewModel.now)
            : progress == LocalProgress.draft
                ? startedLabel(local!.startTime, _viewModel.now)
                : assessedAtLabelFor(participant, situation, _viewModel.now),
        blockedNote: blockedNoteFor(participant, situation),
        muted: situation == ParticipantSituation.other,
        horizontalInset: _inset,
        accentColor: situation == ParticipantSituation.mine
            ? AppColors.primary
            : AppColors.border,
        onTap: _tapActionFor(participant),
        action: _viewModel.canAssign(participant)
            ? _buildAssignButton(participant)
            : null,
        menu: _viewModel.showsRowMenu(participant)
            ? _buildRowMenu(participant, isOffline)
            : null,
      ),
    );
  }

  /// ⋮ da linha: "Editar participante" (ADMIN sempre; consultor com a sessão
  /// em andamento, 02/12/2026) e, só para o ADMIN na linha de quem está com
  /// outro consultor, "Desatribuir participante" (decisão de 09/10/2026), que
  /// segue a regra das ações de ADMIN. Sem conexão fica à vista, apagado. Com
  /// um desatribuir no ar, a linha dele gira e os outros menus não abrem.
  Widget _buildRowMenu(SessionParticipant participant, bool isOffline) {
    final unassigning = _viewModel.unassigningParticipantId;
    if (unassigning == participant.id) {
      return SizedBox.square(
        key: ValueKey('desatribuindo-${participant.id}'),
        dimension: AppSpacing.touchTarget,
        child: const Center(
          child: AppSpinner(color: AppColors.text3),
        ),
      );
    }

    // "Editar participante" precisa de conexão (para o ADMIN a sessão pode até
    // estar encerrada: o cadastro é da pessoa, não da sessão); "Desatribuir"
    // segue a regra de sempre das ações de ADMIN.
    final canUnassign = _viewModel.canUnassign(participant);
    final unassignEnabled =
        canUnassign && _adminActionsEnabled(isOffline) && unassigning == null;
    final editEnabled =
        _viewModel.canEditParticipant && !isOffline && unassigning == null;
    final enabled = unassignEnabled || editEnabled;
    return SizedBox(
      width: AppSpacing.touchTarget,
      height: 32,
      child: PopupMenuButton<_RowAction>(
        key: ValueKey('menu-${participant.id}'),
        tooltip: 'Mais opções',
        enabled: enabled,
        padding: EdgeInsets.zero,
        iconSize: 20,
        icon: Icon(
          AppIcons.more,
          size: 20,
          color: enabled ? AppColors.text3 : AppColors.textMuted,
        ),
        onSelected: (action) => switch (action) {
          _RowAction.unassign => _confirmUnassign(participant),
          _RowAction.edit => _openEditParticipant(participant),
        },
        itemBuilder: (context) => [
          if (canUnassign)
            PopupMenuItem(
              value: _RowAction.unassign,
              enabled: unassignEnabled,
              child: const Text('Desatribuir participante'),
            ),
          PopupMenuItem(
            value: _RowAction.edit,
            enabled: editEnabled,
            child: const Text('Editar participante'),
          ),
        ],
      ),
    );
  }

  /// Salvou lá: o cache já mudou e a lista o lê, então nada a baixar.
  Future<void> _openEditParticipant(SessionParticipant participant) async {
    await _pushAdmin<bool>(
      _AdminScreen.editParticipant,
      AppRoutes.editParticipant(widget.sessionId, participant.id),
    );
  }

  /// Volta para "Pendente" ou, numa reavaliação, para "Não recomendado" — a
  /// mesma regra do backend.
  Future<void> _confirmUnassign(SessionParticipant participant) async {
    final consultant = participant.assignedConsultantName?.trim() ?? '';
    final withWhom = consultant.isEmpty ? 'outro consultor' : consultant;
    final status =
        participant.hasPreviousAssessment ? 'Não recomendado' : 'Pendente';
    final confirmed = await showConfirmDialog(
      context,
      title: 'Desatribuir ${participant.name}?',
      message: 'Está em avaliação com $withWhom. Ao desatribuir, volta para '
          '$status e pode ser avaliado por outro consultor.',
      confirmLabel: 'Desatribuir',
      cancelLabel: 'Voltar',
    );
    if (confirmed && mounted) {
      await _viewModel.unassignAsAdmin(participant.id);
    }
  }

  /// Para onde a linha leva: o checklist (Fase 4) ou o Resultado (Fase 5B) —
  /// também o da avaliação confirmada neste aparelho. Os dois leem o
  /// participante do banco, por isso não recebem `extra`.
  VoidCallback? _tapActionFor(SessionParticipant participant) {
    if (_viewModel.opensChecklist(participant)) {
      return () {
        if (!context.claimOpen()) return;
        context.push(
          AppRoutes.participantChecklist(widget.sessionId, participant.id),
        );
      };
    }
    if (_viewModel.opensResult(participant)) {
      return () {
        if (!context.claimOpen()) return;
        context.push(
          AppRoutes.participantResult(widget.sessionId, participant.id),
        );
      };
    }
    return null;
  }

  Widget _buildAssignButton(SessionParticipant participant) {
    final assigning = _viewModel.assigningParticipantId;

    return AppCtaButton(
      key: ValueKey('atribuir-${participant.id}'),
      label: 'Atribuir a mim',
      icon: AppIcons.assign,
      isLoading: assigning == participant.id,
      // Um de cada vez. Offline também vale: o repositório guarda a reserva no
      // aparelho (só `canAssign`, a regra do app, chega aqui) e o servidor a
      // confirma quando a internet voltar.
      onPressed: assigning != null
          ? null
          : () => _viewModel.assign(participant.id),
    );
  }

  Widget _buildSituationChip(
    SessionParticipant participant,
    ParticipantSituation situation,
  ) {
    final (icon, tone) = switch (situation) {
      ParticipantSituation.mine => (AppIcons.evaluating, StatusTone.info),
      ParticipantSituation.pending => (AppIcons.notStarted, StatusTone.neutral),
      ParticipantSituation.other => (AppIcons.lockedByOther, StatusTone.neutral),
      ParticipantSituation.approved => (AppIcons.approved, StatusTone.success),
      ParticipantSituation.needsReview => (AppIcons.needsReview, StatusTone.danger),
      ParticipantSituation.theoryOnly => (AppIcons.theoryOnly, StatusTone.mauve),
    };

    return StatusChip(
      label: chipLabelFor(participant, situation),
      icon: icon,
      tone: tone,
      dashedBorder: situation == ParticipantSituation.other,
    );
  }

  /// Confirmada e esperando o servidor, ou já aceita mas a sessão ainda não
  /// foi baixada de novo (decisão de 29/09/2026 e revisão de 30/09/2026): a
  /// mesma pílula "Na fila" da aba Sincronizar, "Erro no envio" se o último
  /// envio falhou, ou "Enviada" se já foi aceita. O canvas não tem estes
  /// estados. (O rascunho nunca chega aqui: mostra a hora de início, não a fila.)
  Widget _buildQueueChip(LocalProgress progress) {
    return switch (progress) {
      LocalProgress.failed => const StatusChip(
          label: 'Erro no envio',
          icon: AppIcons.sendFailed,
          tone: StatusTone.danger,
        ),
      LocalProgress.sent => const StatusChip(
          label: 'Enviada',
          icon: AppIcons.syncDone,
          tone: StatusTone.info,
        ),
      LocalProgress.draft || LocalProgress.queued => const StatusChip(
          label: 'Na fila',
          icon: AppIcons.pending,
          tone: StatusTone.neutral,
        ),
    };
  }

  Widget _buildSkeleton() {
    return ListView(
      key: const Key('session-detail-skeleton'),
      children: const [
        SkeletonListItem(),
        SkeletonListItem(),
        SkeletonListItem(),
        SkeletonListItem(),
      ],
    );
  }

  Widget _buildMissingSession() {
    return const Padding(
      padding: EdgeInsets.all(AppSpacing.xl),
      child: InlineNotice(
        icon: AppIcons.sessions,
        message: 'Esta sessão não está mais disponível neste aparelho. '
            'Volte para a lista de sessões.',
      ),
    );
  }
}

/// O que o ⋮ de uma linha oferece ao ADMIN.
enum _RowAction { unassign, edit }

/// As telas de admin que o detalhe abre (ver `_openAdmin`).
enum _AdminScreen { edit, consultants, addParticipant, editParticipant }
