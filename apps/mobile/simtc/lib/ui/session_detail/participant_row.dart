import 'package:flutter/material.dart';

import '../core/theme/app_colors.dart';
import '../core/theme/app_icons.dart';
import '../core/theme/app_spacing.dart';
import '../core/theme/app_typography.dart';

/// Uma linha da lista de participantes da tela 1.4: nome, CNH,
/// chip de situação e, conforme o caso, o horário da avaliação, a nota de
/// bloqueio ou o botão "Atribuir a mim".
///
/// Arquivo próprio por tamanho, não por reuso: embutida na tela, ela
/// atrapalharia a leitura do `build()` (convenção do `login_screen.dart`).
class ParticipantRow extends StatelessWidget {
  const ParticipantRow({
    super.key,
    required this.name,
    required this.cnh,
    this.cnhExpired = false,
    required this.chip,
    this.meta,
    this.blockedNote,
    this.action,
    this.menu,
    this.onTap,
    this.accentColor = AppColors.border,
    this.muted = false,
    this.horizontalInset = AppSpacing.xl,
  });

  final String name;
  /// "Cat. AB · Vence 12/03/2027": o consultor confere a CNH antes de iniciar.
  final String cnh;

  /// CNH vencida: o texto fica em vermelho, sem bloquear nada.
  final bool cnhExpired;
  final Widget chip;

  /// "hoje 08:12" dos concluídos, "Iniciada às 08:12" do rascunho,
  /// "86,7% · aguardando envio" de quem está na fila.
  final String? meta;

  /// Por que a linha não tem ação ("Em avaliação com outro consultor.").
  final String? blockedNote;

  /// Botão sob a linha — hoje, só o "Atribuir a mim".
  final Widget? action;

  /// O ⋮ do ADMIN (Fase 6B), no lugar do chevron: um alvo de 48dp que a tela
  /// monta.
  final Widget? menu;

  /// Nulo = a linha não abre nada, e o chevron some.
  final VoidCallback? onTap;

  /// Traço superior, na cor da situação.
  final Color accentColor;

  /// Fundo apagado para quem está com outro consultor.
  final bool muted;

  /// Recuo das laterais: 20 no celular, 24 no tablet (quadros "4c" e "4e").
  final double horizontalInset;

  // O recuo lateral é de cada parte da linha, e não do contêiner: o cabeçalho
  // com o menu tem um recuo próprio à direita.
  EdgeInsets get _sides => EdgeInsets.symmetric(horizontal: horizontalInset);

  @override
  Widget build(BuildContext context) {
    // O fundo é do `Material`, embaixo do `InkWell`: num `Container` filho
    // dele, pintaria por cima da ondulação do toque (Fase 8C).
    return Material(
      color: muted ? AppColors.background : AppColors.surface,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg - 1),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: accentColor, width: 0.8)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(),
              if (blockedNote != null) ...[
                const SizedBox(height: AppSpacing.sm),
                Padding(
                  padding: _sides,
                  child: Text(blockedNote!, style: AppTypography.meta),
                ),
              ],
              if (action != null) ...[
                const SizedBox(height: AppSpacing.md),
                Padding(padding: _sides, child: action!),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// A fatia da largura da linha que o chip pode ocupar antes de quebrar.
  static const double _chipMaxShare = 0.55;

  Widget _buildHeader() {
    return Padding(
      // Com o menu, o recuo da direita encolhe: é o ícone do ⋮, e não a área
      // de toque de 48dp, que fica na margem da lista — como o "adicionar" do
      // título "Participantes".
      padding: EdgeInsets.only(
        left: horizontalInset,
        right: menu == null ? horizontalInset : horizontalInset - AppSpacing.md,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => _wrapForChevron(Row(
          crossAxisAlignment: menu != null && onTap != null
              ? CrossAxisAlignment.stretch
              : CrossAxisAlignment.center,
          children: [
            Expanded(child: Align(alignment: Alignment.centerLeft, child: _buildIdentity())),
            const SizedBox(width: AppSpacing.md),
            // Um chip longo ("Avaliando · você · aguardando internet") quebra
            // em duas linhas em vez de empurrar o nome e estourar a linha.
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: constraints.maxWidth * _chipMaxShare,
              ),
              child: Center(child: chip),
            ),
            if (menu != null && onTap != null)
              _buildMenuOverChevron()
            else if (menu != null)
              menu!
            else if (onTap != null) ...[
              const SizedBox(width: AppSpacing.xs),
              const Icon(AppIcons.chevronRight, size: 24, color: AppColors.text3),
            ],
          ],
        )),
      ),
    );
  }

  /// Com o ⋮ acima da seta, a linha estica até a altura do cabeçalho para a
  /// seta ficar no meio dele.
  Widget _wrapForChevron(Widget row) =>
      menu != null && onTap != null ? IntrinsicHeight(child: row) : row;

  /// O ⋮ do ADMIN no alto, acima da seta (01/12/2026): a seta fica centrada na
  /// altura do cabeçalho e o ⋮ (menor) encosta no topo.
  Widget _buildMenuOverChevron() {
    // 76 de altura mínima: a seta (24) no meio começa em 26, e o ⋮ (alvo de
    // 32, ícone de 20) termina antes disso.
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minWidth: AppSpacing.touchTarget,
        maxWidth: AppSpacing.touchTarget,
        minHeight: 76,
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          const Icon(AppIcons.chevronRight, size: 24, color: AppColors.text3),
          Align(alignment: Alignment.topCenter, child: menu!),
        ],
      ),
    );
  }

  Widget _buildIdentity() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          name,
          style: AppTypography.cardTitle.copyWith(
            color: muted ? AppColors.text2 : AppColors.text,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          cnh,
          style: cnhExpired
              ? AppTypography.code.copyWith(color: AppColors.dangerInk)
              : AppTypography.code,
        ),
        if (meta != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(meta!, style: AppTypography.meta),
        ],
      ],
    );
  }
}
