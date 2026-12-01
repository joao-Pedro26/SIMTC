import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_icons.dart';
import '../theme/app_spacing.dart';
import '../theme/app_typography.dart';

/// A observação do instrutor sobre uma falta: rótulo "Observação do
/// instrutor" e o texto livre. Visual da cor da marca (fundo `primarySoft`),
/// distinto da caixa amarela do comentário do catálogo.
///
/// Sem [onToggle] (o Resultado), é uma caixa só de leitura, sempre aberta.
/// Com [onToggle] (o checklist), é recolhível: [expanded] diz se está aberta,
/// o toque na caixa abre e fecha, e [onEdit] (se houver) mostra o ícone de
/// editar na linha do título, só com a caixa aberta.
class InstructorObservation extends StatelessWidget {
  const InstructorObservation({
    super.key,
    required this.text,
    this.expanded = true,
    this.onToggle,
    this.onEdit,
  });

  final String text;
  final bool expanded;
  final VoidCallback? onToggle;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final toggle = onToggle;
    // O fundo é do próprio Material para a tinta do toque aparecer.
    final box = Material(
      color: AppColors.primarySoft,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: AppColors.primarySurface),
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      clipBehavior: Clip.antiAlias,
      child: toggle == null
          ? _readOnly()
          : InkWell(onTap: toggle, child: _collapsible()),
    );
    if (toggle == null) return box;
    return Semantics(button: true, expanded: expanded, child: box);
  }

  Widget _readOnly() {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm + 2,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(AppIcons.edit, size: 16, color: AppColors.primaryDark),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Observação do instrutor',
                    style: AppTypography.instructorObservationLabel),
                const SizedBox(height: AppSpacing.xxs),
                Text(text, style: AppTypography.instructorObservation),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _collapsible() {
    final chevron = Icon(
      expanded ? AppIcons.expandLess : AppIcons.expandMore,
      size: 22,
      color: AppColors.primaryDark,
    );

    if (!expanded) {
      return ConstrainedBox(
        constraints: const BoxConstraints(minHeight: AppSpacing.touchTarget),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm + 2,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Observação: $text',
                  style: AppTypography.instructorObservation,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              chevron,
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        0,
        AppSpacing.md,
        AppSpacing.sm + 2,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: AppSpacing.touchTarget,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Observação do instrutor',
                    style: AppTypography.instructorObservationLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (onEdit != null)
                  // `container`: o ícone é um alvo à parte para o leitor de
                  // tela, não se funde ao botão da caixa.
                  Semantics(
                    container: true,
                    child: IconButton(
                      tooltip: 'Editar observação',
                      icon: const Icon(AppIcons.edit, size: 20, color: AppColors.primaryDark),
                      onPressed: onEdit,
                    ),
                  ),
                chevron,
              ],
            ),
          ),
          Text(text, style: AppTypography.instructorObservation),
        ],
      ),
    );
  }
}
