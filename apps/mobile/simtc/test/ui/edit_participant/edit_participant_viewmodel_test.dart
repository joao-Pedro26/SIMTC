import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:simtc/data/models/session_participant.dart';
import 'package:simtc/data/repositories/participant_repository.dart';
import 'package:simtc/data/services/api/api_exception.dart';
import 'package:simtc/data/services/connectivity_service.dart';
import 'package:simtc/ui/edit_participant/edit_participant_viewmodel.dart';
import 'package:simtc/utils/result.dart';

class _MockParticipantRepository extends Mock implements ParticipantRepository {}

class _FakeConnectivity extends ConnectivityService {
  bool offline = false;

  @override
  bool get isOffline => offline;

  @override
  bool get isOnline => !offline;
}

void main() {
  late _MockParticipantRepository participants;
  late _FakeConnectivity connectivity;

  const stored = SessionParticipant(
    id: 'tp-1',
    sessionId: 'sess-1',
    name: 'Ana',
    maskedCpf: '042.118.***-**',
    participationType: ParticipationType.teoricaEPratica,
    status: ParticipantStatus.pendente,
    email: 'ana@x.com',
    cnhCategory: 'B',
    cnhExpiration: '2026-01-10',
  );

  setUp(() {
    participants = _MockParticipantRepository();
    connectivity = _FakeConnectivity();
    when(() => participants.findParticipant('tp-1'))
        .thenAnswer((_) async => stored);
  });

  void updateAnswers(Result<bool> result) {
    when(() => participants.updateData(
          any(),
          name: any(named: 'name'),
          email: any(named: 'email'),
          cnhCategory: any(named: 'cnhCategory'),
          cnhExpiration: any(named: 'cnhExpiration'),
        )).thenAnswer((_) async => result);
  }

  Future<EditParticipantViewModel> opened({DateTime? now}) async {
    final vm = EditParticipantViewModel(
      participantId: 'tp-1',
      participantRepository: participants,
      connectivity: connectivity,
      now: () => now ?? DateTime(2026, 12, 1),
    );
    addTearDown(vm.dispose);
    await vm.init();
    return vm;
  }

  test('começa com os dados do cadastro, a validade como dd/mm/aaaa', () async {
    final vm = (await opened());

    expect(vm.isLoading, isFalse);
    expect(vm.name, 'Ana');
    expect(vm.email, 'ana@x.com');
    expect(vm.cnhCategory, 'B');
    expect(vm.cnhExpirationText, '10/01/2026');
    expect(vm.maskedCpf, '042.118.***-**');
    expect(vm.canSave, isFalse, reason: 'nada mudou');
  });

  test('participante que não está no aparelho: notFound', () async {
    when(() => participants.findParticipant('tp-1')).thenAnswer((_) async => null);

    final vm = (await opened());

    expect(vm.notFound, isTrue);
    expect(vm.canSave, isFalse);
  });

  group('canSave', () {
    test('uma mudança válida habilita', () async {
      final vm = (await opened())..setName('Ana Paula');
      expect(vm.canSave, isTrue);
    });

    test('nome vazio ou só espaços não salva', () async {
      final vm = (await opened())..setName('   ');
      expect(vm.canSave, isFalse);
    });

    test('e-mail inválido não salva; vazio salva (limpa)', () async {
      final vm = (await opened())..setEmail('ana@');
      expect(vm.isEmailValid, isFalse);
      expect(vm.canSave, isFalse);

      vm.setEmail('');
      expect(vm.isEmailValid, isTrue);
      expect(vm.canSave, isTrue);
    });

    test('categoria sem validade (ou o contrário) não salva', () async {
      final vm = (await opened())..setCnhExpiration('');
      expect(vm.canSave, isFalse);

      vm
        ..setCnhCategory(null)
        ..setCnhExpiration('');
      expect(vm.canSave, isTrue, reason: 'limpar a CNH inteira vale');
    });

    test('data incompleta ou impossível não salva', () async {
      final vm = (await opened())..setCnhExpiration('12/03/2');
      expect(vm.canSave, isFalse);

      vm.setCnhExpiration('30/02/2027');
      expect(vm.cnhExpirationError, isNotNull);
      expect(vm.canSave, isFalse);
    });

    test('validade vencida é aceita, e marcada como vencida', () async {
      final vm = (await opened(now: DateTime(2026, 12, 1)))
        ..setCnhExpiration('10/02/2026');

      expect(vm.cnhExpirationError, isNull);
      expect(vm.cnhExpired, isTrue);
      expect(vm.canSave, isTrue);

      vm.setCnhExpiration('10/02/2027');
      expect(vm.cnhExpired, isFalse);
    });
  });

  group('save', () {
    test('sem internet: não chama o repositório e diz para conectar', () async {
      connectivity.offline = true;
      final vm = (await opened())..setName('Ana Paula');

      final saved = await vm.save();

      expect(saved, isFalse);
      expect(vm.errorMessage, 'Conecte-se para editar o participante.');
      verifyNever(() => participants.updateData(any(),
          name: any(named: 'name'),
          email: any(named: 'email'),
          cnhCategory: any(named: 'cnhCategory'),
          cnhExpiration: any(named: 'cnhExpiration')));
    });

    test('manda o nome sem espaços nas pontas, a CNH como AAAA-MM-DD, e devolve true',
        () async {
      updateAnswers(const Success(true));
      final vm = (await opened())
        ..setName('  Ana Paula ')
        ..setCnhCategory('AB')
        ..setCnhExpiration('12/03/2027');

      final saved = await vm.save();

      expect(saved, isTrue);
      expect(vm.documentsCleared, isTrue);
      verify(() => participants.updateData('tp-1',
          name: 'Ana Paula',
          email: null,
          cnhCategory: (value: 'AB'),
          cnhExpiration: (value: '2027-03-12'))).called(1);
    });

    test('e-mail e CNH vazios vão como null', () async {
      updateAnswers(const Success(false));
      final vm = (await opened())
        ..setEmail('')
        ..setCnhCategory(null)
        ..setCnhExpiration('');

      await vm.save();

      expect(vm.documentsCleared, isFalse);
      verify(() => participants.updateData('tp-1',
          name: null,
          email: (value: null),
          cnhCategory: (value: null),
          cnhExpiration: (value: null))).called(1);
    });

    test('recusa do servidor: false, com a mensagem, e a tela segue aberta', () async {
      updateAnswers(const Failure<bool>(
        ApiException(message: 'E-mail inválido', statusCode: 400),
        'E-mail inválido',
      ));
      final vm = (await opened())..setName('Ana Paula');

      final saved = await vm.save();

      expect(saved, isFalse);
      expect(vm.errorMessage, 'E-mail inválido');
      expect(vm.isSaving, isFalse);
    });

    test('só o e-mail mudou: só o e-mail vai (o resto do cache pode estar velho)',
        () async {
      updateAnswers(const Success(false));
      final vm = (await opened())..setEmail('nova@x.com');

      await vm.save();

      verify(() => participants.updateData('tp-1',
          name: null,
          email: (value: 'nova@x.com'),
          cnhCategory: null,
          cnhExpiration: null)).called(1);
    });

    test('cache sem e-mail (versão antiga): corrigir só a validade não manda o e-mail',
        () async {
      when(() => participants.findParticipant('tp-1')).thenAnswer((_) async =>
          const SessionParticipant(
            id: 'tp-1',
            sessionId: 'sess-1',
            name: 'Ana',
            maskedCpf: '042.118.***-**',
            participationType: ParticipationType.teoricaEPratica,
            status: ParticipantStatus.pendente,
            cnhCategory: 'B',
            cnhExpiration: '2026-01-10',
          ));
      updateAnswers(const Success(false));
      final vm = (await opened())..setCnhExpiration('12/03/2027');

      await vm.save();

      verify(() => participants.updateData('tp-1',
          name: null,
          email: null,
          cnhCategory: null,
          cnhExpiration: (value: '2027-03-12'))).called(1);
    });

    test('nome gravado com espaço nas pontas: sem mudança, o Salvar fica fechado',
        () async {
      when(() => participants.findParticipant('tp-1')).thenAnswer((_) async =>
          const SessionParticipant(
            id: 'tp-1',
            sessionId: 'sess-1',
            name: 'Ana ',
            maskedCpf: '042.118.***-**',
            participationType: ParticipationType.teoricaEPratica,
            status: ParticipantStatus.pendente,
          ));

      final vm = await opened();

      expect(vm.hasChanges, isFalse);
      expect(vm.canSave, isFalse);
    });

    test('CNH incompleta no cadastro (só categoria): dá para corrigir o nome', () async {
      when(() => participants.findParticipant('tp-1')).thenAnswer((_) async =>
          const SessionParticipant(
            id: 'tp-1',
            sessionId: 'sess-1',
            name: 'Ana',
            maskedCpf: '042.118.***-**',
            participationType: ParticipationType.teoricaEPratica,
            status: ParticipantStatus.pendente,
            cnhCategory: 'B',
          ));
      final vm = (await opened())..setName('Ana Paula');

      expect(vm.canSave, isTrue);

      vm.setCnhExpiration('12/03/2027');
      expect(vm.canSave, isTrue, reason: 'agora a CNH está completa');

      vm.setCnhCategory(null);
      expect(vm.canSave, isFalse, reason: 'mexeu na CNH e deixou pela metade');
    });

    test('dois toques seguidos chamam o repositório uma vez só', () async {
      final pending = Completer<Result<bool>>();
      when(() => participants.updateData(any(),
          name: any(named: 'name'),
          email: any(named: 'email'),
          cnhCategory: any(named: 'cnhCategory'),
          cnhExpiration: any(named: 'cnhExpiration'))).thenAnswer((_) => pending.future);
      final vm = (await opened())..setName('Ana Paula');

      final first = vm.save();
      final second = await vm.save();
      pending.complete(const Success(false));

      expect(second, isFalse);
      expect(await first, isTrue);
      verify(() => participants.updateData(any(),
          name: any(named: 'name'),
          email: any(named: 'email'),
          cnhCategory: any(named: 'cnhCategory'),
          cnhExpiration: any(named: 'cnhExpiration'))).called(1);
    });
  });
}
