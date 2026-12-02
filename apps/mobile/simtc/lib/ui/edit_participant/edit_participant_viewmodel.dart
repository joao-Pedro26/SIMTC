import 'package:flutter/foundation.dart';

import '../../data/models/session_participant.dart';
import '../../data/repositories/participant_repository.dart';
import '../../data/services/connectivity_service.dart';
import '../../utils/calendar_date.dart';
import '../../utils/email.dart';
import '../../utils/result.dart';

/// Estado da tela "Editar participante" (01/12/2026), só para ADMIN: corrige
/// nome, e-mail e CNH de quem já está inscrito. O CPF só aparece (mascarado).
///
/// Só online: o app é offline-first para a avaliação, mas esta correção mexe no
/// cadastro compartilhado do servidor, e uma fila offline seria muito mais
/// complicada que "conecte-se para editar". O cache local só muda depois do 200
/// (ver `ParticipantRepository.updateData`).
///
/// A CNH vale vazia (categoria e validade limpas) ou completa; vencida é
/// aceita — o erro que motivou a tela foi justamente a validade digitada
/// errada na inscrição.
class EditParticipantViewModel extends ChangeNotifier {
  EditParticipantViewModel({
    required this.participantId,
    required ParticipantRepository participantRepository,
    required ConnectivityService connectivity,
    DateTime Function()? now,
  })  : _participantRepository = participantRepository,
        _connectivity = connectivity,
        _now = now ?? DateTime.now;

  final String participantId;
  final ParticipantRepository _participantRepository;
  final ConnectivityService _connectivity;
  final DateTime Function() _now;

  static const String offlineMessage = 'Conecte-se para editar o participante.';
  static const String _saveFailed =
      'Não foi possível salvar o participante. Tente de novo.';

  bool _disposed = false;
  bool _loading = true;
  bool _saving = false;
  bool _documentsCleared = false;
  String? _errorMessage;

  SessionParticipant? _participant;

  late String _name;
  late String _email;
  String? _cnhCategory;
  late String _cnhExpirationText;

  bool get isLoading => _loading;

  /// O participante não está no aparelho (a lista foi limpa, por exemplo).
  bool get notFound => !_loading && _participant == null;

  bool get isSaving => _saving;

  /// Depois de um `save()` bem-sucedido: o servidor apagou certificado e
  /// relatório já gerados (nome ou CNH mudaram).
  bool get documentsCleared => _documentsCleared;

  String? get errorMessage => _errorMessage;

  String get maskedCpf => _participant?.maskedCpf ?? '';
  String get name => _name;
  String get email => _email;
  String? get cnhCategory => _cnhCategory;
  String get cnhExpirationText => _cnhExpirationText;

  /// E-mail vazio é válido (opcional, e vazio limpa o que estava gravado).
  bool get isEmailValid => _email.trim().isEmpty || isValidEmail(_email.trim());

  /// Só com a data completa (10 caracteres) e impossível: o campo incompleto
  /// ainda está sendo digitado, e o botão fica travado sem acusar erro.
  String? get cnhExpirationError =>
      _cnhExpirationText.length == 10 &&
              calendarDateFromBr(_cnhExpirationText) == null
          ? 'Data inválida.'
          : null;

  /// A validade é uma data válida e já passou. Não bloqueia nada: só avisa.
  bool get cnhExpired {
    final date = calendarDateFromBr(_cnhExpirationText);
    return date != null && isCalendarDateBefore(date, _now());
  }

  bool get _cnhValid {
    final hasCategory = _cnhCategory != null;
    final hasDate = _cnhExpirationText.isNotEmpty;
    if (hasCategory != hasDate) return false;
    return !hasDate || calendarDateFromBr(_cnhExpirationText) != null;
  }

  bool get hasChanges {
    final original = _participant;
    if (original == null) return false;
    final originalDate = original.cnhExpiration == null
        ? ''
        : brDateFromCalendar(original.cnhExpiration!);
    return _name.trim() != original.name ||
        _email.trim() != (original.email ?? '') ||
        _cnhCategory != original.cnhCategory ||
        _cnhExpirationText != originalDate;
  }

  bool get canSave =>
      !_loading &&
      !_saving &&
      _participant != null &&
      _name.trim().isNotEmpty &&
      isEmailValid &&
      _cnhValid &&
      hasChanges;

  Future<void> init() async {
    final participant =
        await _participantRepository.findParticipant(participantId);
    if (_disposed) return;
    _participant = participant;
    _name = participant?.name ?? '';
    _email = participant?.email ?? '';
    _cnhCategory = participant?.cnhCategory;
    final expiration = participant?.cnhExpiration;
    _cnhExpirationText = expiration == null ? '' : brDateFromCalendar(expiration);
    _loading = false;
    notifyListeners();
  }

  void setName(String value) {
    _name = value;
    _touch();
  }

  void setEmail(String value) {
    _email = value;
    _touch();
  }

  void setCnhCategory(String? value) {
    _cnhCategory = value;
    _touch();
  }

  void setCnhExpiration(String value) {
    _cnhExpirationText = value;
    _touch();
  }

  void _touch() {
    _errorMessage = null;
    notifyListeners();
  }

  /// Devolve `true` se o servidor gravou. Sem internet, ou com a recusa do
  /// servidor, devolve `false` com [errorMessage] e a tela segue aberta.
  Future<bool> save() async {
    if (!canSave) return false;
    if (_connectivity.isOffline) {
      _errorMessage = offlineMessage;
      notifyListeners();
      return false;
    }

    _saving = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final email = _email.trim();
      final date = calendarDateFromBr(_cnhExpirationText);
      final result = await _participantRepository.updateData(
        participantId,
        name: _name.trim(),
        email: email.isEmpty ? null : email,
        cnhCategory: _cnhCategory,
        cnhExpiration: date,
      );
      switch (result) {
        case Success(data: final cleared):
          _documentsCleared = cleared;
          return true;
        case Failure(message: final message):
          _errorMessage = message ?? _saveFailed;
          return false;
      }
    } catch (_) {
      _errorMessage = _saveFailed;
      return false;
    } finally {
      _saving = false;
      notifyListeners();
    }
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
