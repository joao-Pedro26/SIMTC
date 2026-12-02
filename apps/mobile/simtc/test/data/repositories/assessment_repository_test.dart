// `isNull`/`isNotNull` são escondidos de propósito: `package:drift/drift.dart`
// exporta funções top-level com esses nomes, que conflitam com os matchers de
// `package:flutter_test` (ver `app_database_test.dart`).
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simtc/data/models/remote_assessment.dart';
import 'package:simtc/data/repositories/assessment_repository.dart';
import 'package:simtc/data/services/api/api_exception.dart';
import 'package:simtc/data/services/local/app_database.dart';
import 'package:simtc/utils/result.dart';

void main() {
  late AppDatabase db;
  late AssessmentRepository repository;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repository = AssessmentRepository(database: db);
  });

  tearDown(() => db.close());

  /// Abre o rascunho de [participantId] para [owner] — o caminho do checklist.
  /// [consultant] é o `Consultant.id` de [owner].
  Future<LocalAssessment> open(
    String participantId, {
    String owner = 'user-1',
    String? consultant = 'c-1',
  }) {
    return repository.openDraft(
      trainingParticipantId: participantId,
      sessionId: 'sess-1',
      ownerUserId: owner,
      consultantId: consultant,
    );
  }

  Future<LocalAssessment> row(String id) {
    return (db.select(db.localAssessments)..where((t) => t.id.equals(id)))
        .getSingle();
  }

  /// Um rascunho direto no banco, sem a regra de um por vez: para os testes
  /// que precisam de vários rascunhos do mesmo consultor ao mesmo tempo.
  Future<LocalAssessment> insertDraft(
    String participantId, {
    String owner = 'user-1',
    String sessionId = 'sess-1',
    DateTime? startTime,
  }) async {
    final id = 'draft-$participantId-$owner';
    await db.into(db.localAssessments).insert(
          LocalAssessmentsCompanion.insert(
            id: id,
            trainingParticipantId: participantId,
            sessionId: sessionId,
            date: DateTime(2026, 9, 29),
            startTime: startTime ?? DateTime(2026, 9, 29, 8),
            syncStatus: LocalSyncStatus.draft,
            createdAt: DateTime(2026, 9, 29, 8),
            updatedAt: DateTime(2026, 9, 29, 8),
            ownerUserId: Value(owner),
          ),
        );
    return row(id);
  }

  Future<void> write(String id, LocalAssessmentsCompanion changes) {
    return (db.update(db.localAssessments)..where((t) => t.id.equals(id)))
        .write(changes);
  }

  Future<void> seedSession({DateTime? date}) {
    return db.into(db.sessions).insert(
          SessionsCompanion.insert(
            id: 'sess-1',
            companyName: 'Bracell',
            courseName: 'Direção Defensiva',
            city: 'Itabira',
            state: 'MG',
            status: 'EM_ANDAMENTO',
            date: Value(date),
            cachedAt: DateTime(2026, 9, 12, 8),
          ),
        );
  }

  /// O participante no cache, como o detalhe da sessão o grava: em avaliação
  /// com [consultant]. É o que faz a avaliação dele "ainda dar para abrir".
  Future<void> seedParticipant(
    String id, {
    String? consultant = 'c-1',
    String status = 'EM_AVALIACAO',
  }) {
    return db.into(db.participants).insert(
          ParticipantsCompanion.insert(
            id: id,
            sessionId: 'sess-1',
            name: 'Participante $id',
            cpf: '042.118.***-**',
            participationType: 'TEORICA_E_PRATICA',
            status: status,
            assignedConsultantId: Value(consultant),
            cachedAt: DateTime(2026, 9, 12, 8),
          ),
        );
  }

  group('openDraft', () {
    test('cria um rascunho novo em draft, com startTime agora e o dono', () async {
      final assessment = await open('tp-1');

      final saved = await db.select(db.localAssessments).getSingle();
      expect(saved.id, assessment.id);
      expect(assessment.trainingParticipantId, 'tp-1');
      expect(assessment.sessionId, 'sess-1');
      expect(assessment.syncStatus, LocalSyncStatus.draft);
      expect(assessment.endTime, isNull);
      expect(assessment.startTime, isNotNull);
      expect(assessment.ownerUserId, 'user-1');
    });

    test('a data da avaliação é a data de calendário da sessão', () async {
      await seedSession(date: DateTime(2026, 9, 12));

      final assessment = await open('tp-1');

      expect(assessment.date, DateTime(2026, 9, 12));
    });

    test('sessão sem data (ou fora do cache) usa a data de hoje', () async {
      final assessment = await open('tp-1');

      final now = DateTime.now();
      expect(assessment.date, DateTime(now.year, now.month, now.day));
    });

    test('retoma o rascunho do próprio dono, sem duplicar', () async {
      final first = await open('tp-1');

      final second = await open('tp-1');

      expect(second.id, first.id);
      expect(second.startTime, first.startTime);
      expect(await db.select(db.localAssessments).get(), hasLength(1));
    });

    test('avaliação já enviada começa um rascunho novo — é uma reavaliação',
        () async {
      final first = await open('tp-1');
      await repository.mark(
        localAssessmentId: first.id,
        infractionId: 'inf-1',
        infractionNoteId: 'note-b',
      );
      await repository.confirm(first.id, participantName: 'Ana', score: 96);
      await repository.saveSendResults({first.id: null}, at: DateTime(2026, 9, 29, 9));

      final again = await open('tp-1');

      expect(again.id, isNot(first.id));
      expect(again.syncStatus, LocalSyncStatus.draft);
      expect(again.endTime, isNull);
      expect(await db.select(db.localAssessments).get(), hasLength(1));
      expect(await db.select(db.localAssessmentItems).get(), isEmpty,
          reason: 'as marcações da avaliação enviada saem junto com ela');
    });

    test(
        'rascunho de outro consultor não é reaproveitado: começa um novo, sem '
        'as marcações dele', () async {
      final theirs = await open('tp-1', owner: 'user-2');
      await repository.mark(
        localAssessmentId: theirs.id,
        infractionId: 'inf-1',
        infractionNoteId: 'note-m',
      );

      final mine = await open('tp-1');

      expect(mine.id, isNot(theirs.id));
      expect(mine.ownerUserId, 'user-1');
      expect(await repository.loadItems(mine.id), isEmpty);
      expect(await db.select(db.localAssessments).get(), hasLength(1));
    });

    test(
        'rascunho sem dono (de antes da Fase 5A) passa a ser de quem abriu, '
        'com as marcações', () async {
      final legacy = await open('tp-1');
      await repository.mark(
        localAssessmentId: legacy.id,
        infractionId: 'inf-1',
        infractionNoteId: 'note-b',
      );
      await write(legacy.id, const LocalAssessmentsCompanion(ownerUserId: Value(null)));

      final reopened = await open('tp-1');

      expect(reopened.id, legacy.id);
      expect(reopened.ownerUserId, 'user-1');
      expect((await row(legacy.id)).ownerUserId, 'user-1');
      expect(await repository.loadItems(legacy.id), hasLength(1));
    });

    test('avaliação na fila nunca é zerada — nem pelo dono, nem por outro',
        () async {
      final queued = await open('tp-1');
      await repository.confirm(queued.id, participantName: 'Ana', score: 80);

      final byOwner = await open('tp-1');
      final byOther = await open('tp-1', owner: 'user-2');

      expect(byOwner.id, queued.id);
      expect(byOther.id, queued.id);
      expect(byOther.syncStatus, LocalSyncStatus.pendingSync);
    });
  });

  test('confirmar grava o fim pedido — e a hora do toque se nenhum for dado',
      () async {
    final a = await open('tp-1');
    final b = await insertDraft('tp-2');

    await repository.confirm(a.id,
        participantName: 'A', score: 90, endTime: DateTime(2026, 9, 30, 8, 31));
    await repository.confirm(b.id, participantName: 'B', score: 90);

    final rows = {
      for (final row in await db.select(db.localAssessments).get())
        row.id: row.endTime,
    };
    expect(rows[a.id], DateTime(2026, 9, 30, 8, 31));
    expect(rows[b.id], isNotNull);
  });

  test('confirmar grava o início pedido; sem ele, o início do rascunho fica',
      () async {
    final a = await insertDraft('tp-1', startTime: DateTime(2026, 9, 30, 8, 10));
    final b = await insertDraft('tp-2', startTime: DateTime(2026, 9, 30, 8, 10));

    await repository.confirm(a.id,
        participantName: 'A',
        score: 90,
        startTime: DateTime(2026, 9, 30, 8, 5),
        endTime: DateTime(2026, 9, 30, 8, 31));
    await repository.confirm(b.id,
        participantName: 'B', score: 90, endTime: DateTime(2026, 9, 30, 8, 31));

    expect((await row(a.id)).startTime, DateTime(2026, 9, 30, 8, 5));
    expect((await row(b.id)).startTime, DateTime(2026, 9, 30, 8, 10));
  });

  group('um por vez', () {
    // A sessão em andamento e o tp-1 com o consultor: é o que faz o rascunho
    // dele contar — só bloqueia a avaliação que ainda dá para abrir (decisão
    // de 06/10/2026).
    setUp(() async {
      await seedSession();
      await seedParticipant('tp-1');
    });

    Future<LocalAssessment?> other(
      String except, {
      String owner = 'user-1',
      String? consultant = 'c-1',
    }) {
      return repository.findInProgressOther(
        ownerUserId: owner,
        consultantId: consultant,
        exceptTrainingParticipantId: except,
      );
    }

    test('acha o rascunho de outro participante do mesmo consultor', () async {
      final a = await open('tp-1');

      expect((await other('tp-2'))?.id, a.id);
      expect(await other('tp-1'), isNull, reason: 'o próprio não conta');
      expect(await other('tp-2', owner: 'user-2', consultant: 'c-2'), isNull,
          reason: 'o rascunho é de outro consultor');
    });

    test('só o rascunho conta: confirmada, na fila ou enviada liberam', () async {
      final a = await open('tp-1');
      await repository.confirm(a.id, participantName: 'A', score: 90);
      expect(await other('tp-2'), isNull, reason: 'na fila');

      await repository.saveSendResults({a.id: null}, at: DateTime(2026, 9, 30, 9));
      expect(await other('tp-2'), isNull, reason: 'enviada');
    });

    test('iniciar outro participante é recusado enquanto há um em andamento',
        () async {
      final a = await open('tp-1');

      await expectLater(
        open('tp-2'),
        throwsA(isA<EvaluationInProgressException>()
            .having((e) => e.trainingParticipantId, 'trainingParticipantId', 'tp-1')),
      );

      final rows = await db.select(db.localAssessments).get();
      expect(rows.map((r) => r.id), [a.id], reason: 'nada foi gravado');
    });

    test('reabrir o que está em andamento continua valendo, e confirmar libera '
        'o próximo', () async {
      final a = await open('tp-1');
      expect((await open('tp-1')).id, a.id);

      await repository.confirm(a.id, participantName: 'A', score: 90);
      final next = await open('tp-2');

      expect(next.trainingParticipantId, 'tp-2');
      expect(next.syncStatus, LocalSyncStatus.draft);
    });

    test('o rascunho de outro consultor não bloqueia', () async {
      await open('tp-1', owner: 'user-2', consultant: 'c-2');

      final mine = await open('tp-2');

      expect(mine.ownerUserId, 'user-1');
    });

    group('avaliação presa', () {
      Future<void> setSessionStatus(String status) {
        return (db.update(db.sessions)..where((t) => t.id.equals('sess-1')))
            .write(SessionsCompanion(status: Value(status)));
      }

      Future<void> setParticipant({
        required String status,
        required String? consultant,
      }) {
        return (db.update(db.participants)..where((t) => t.id.equals('tp-1')))
            .write(
          ParticipantsCompanion(
            status: Value(status),
            assignedConsultantId: Value(consultant),
          ),
        );
      }

      test('sessão que não está mais em andamento: o rascunho deixa de bloquear',
          () async {
        final a = await open('tp-1');

        for (final status in ['CONCLUIDO', 'CANCELADO', 'PLANEJADO']) {
          await setSessionStatus(status);
          expect(await other('tp-2'), isNull, reason: status);
        }

        await setSessionStatus('EM_ANDAMENTO');
        expect((await other('tp-2'))?.id, a.id, reason: 'voltou a andamento');
      });

      test('sessão que saiu do aparelho (o consultor foi removido dela)',
          () async {
        await open('tp-1');
        await db.delete(db.participants).go();
        await db.delete(db.sessions).go();

        expect(await other('tp-2'), isNull);
      });

      test('participante liberado, com outro consultor ou sem dono', () async {
        await open('tp-1');

        await setParticipant(status: 'PENDENTE', consultant: null);
        expect(await other('tp-2'), isNull, reason: 'liberado: voltou a pendente');

        await setParticipant(status: 'EM_AVALIACAO', consultant: 'c-outro');
        expect(await other('tp-2'), isNull, reason: 'com outro consultor');

        await setParticipant(status: 'EM_AVALIACAO', consultant: null);
        expect(await other('tp-2'), isNull, reason: 'em avaliação, sem dono');
      });

      test('nada é apagado: se o participante volta, o rascunho volta a bloquear',
          () async {
        final a = await open('tp-1');
        await setParticipant(status: 'PENDENTE', consultant: null);

        expect(await other('tp-2'), isNull);
        final rows = await db.select(db.localAssessments).get();
        expect(rows.map((r) => r.id), [a.id], reason: 'continua guardado');

        await setParticipant(status: 'EM_AVALIACAO', consultant: 'c-1');
        expect((await other('tp-2'))?.id, a.id);
      });

      test('sem perfil de consultor, nenhum participante está com o usuário',
          () async {
        await open('tp-1');

        expect(await other('tp-2', consultant: null), isNull);
      });

      test('com um rascunho preso e outro que ainda abre, bloqueia o que abre',
          () async {
        // O tp-0 começou antes e ficou preso: não está mais com o consultor.
        await seedParticipant('tp-0', status: 'PENDENTE', consultant: null);
        await insertDraft('tp-0');
        final a = await open('tp-1');

        expect((await other('tp-2'))?.id, a.id);
      });

      test('iniciar outro participante passa quando o rascunho antigo ficou preso',
          () async {
        final a = await open('tp-1');
        await setParticipant(status: 'PENDENTE', consultant: null);

        final next = await open('tp-2');

        expect(next.trainingParticipantId, 'tp-2');
        final rows = await db.select(db.localAssessments).get();
        expect(rows.map((r) => r.id), unorderedEquals([a.id, next.id]),
            reason: 'o preso continua guardado');
      });
    });

    // O participante foi liberado com a avaliação pela metade, o consultor
    // começou outra, e o primeiro voltou para ele: são duas em andamento, e
    // vale a que começou por último (decisão de 09/10/2026).
    group('avaliação antiga que volta', () {
      late LocalAssessment old;
      late LocalAssessment recent;

      setUp(() async {
        await seedParticipant('tp-2');
        old = await insertDraft('tp-1', startTime: DateTime(2026, 9, 29, 8, 12));
        recent = await insertDraft('tp-2', startTime: DateTime(2026, 9, 29, 8, 30));
      });

      Future<LocalAssessment?> otherAfter(String except, DateTime startedAfter) {
        return repository.findInProgressOther(
          ownerUserId: 'user-1',
          consultantId: 'c-1',
          exceptTrainingParticipantId: except,
          startedAfter: startedAfter,
        );
      }

      test('só a avaliação que começou depois faz a outra esperar', () async {
        expect((await otherAfter('tp-1', old.startTime))?.id, recent.id);
        expect(await otherAfter('tp-2', recent.startTime), isNull);
      });

      test('sem o corte de horário, qualquer outra em andamento conta — é a '
          'regra de quem vai iniciar uma avaliação nova', () async {
        expect((await other('tp-1'))?.id, recent.id);
        expect((await other('tp-2'))?.id, old.id);
        // A que começou primeiro vem primeiro.
        expect((await other('tp-3'))?.id, old.id);
      });

      test('continuar a antiga é recusado enquanto a mais nova está em '
          'andamento, e nada muda', () async {
        await expectLater(
          open('tp-1'),
          throwsA(isA<EvaluationInProgressException>()
              .having((e) => e.trainingParticipantId, 'trainingParticipantId', 'tp-2')),
        );

        expect((await row(old.id)).startTime, old.startTime);
      });

      test('a mais nova continua abrindo, sem esperar pela antiga', () async {
        final again = await open('tp-2');

        expect(again.id, recent.id);
        expect(again.startTime, recent.startTime);
      });

      test('com a mais nova confirmada ou descartada, a antiga volta a abrir, '
          'com a mesma hora de início', () async {
        await repository.confirm(recent.id, participantName: 'B', score: 90);

        final again = await open('tp-1');

        expect(again.id, old.id);
        expect(again.startTime, old.startTime);
      });

      test('a mais nova que ficou presa não segura a antiga', () async {
        await (db.update(db.participants)..where((t) => t.id.equals('tp-2')))
            .write(const ParticipantsCompanion(
          status: Value('PENDENTE'),
          assignedConsultantId: Value(null),
        ));

        final again = await open('tp-1');

        expect(again.id, old.id);
      });

      test('avaliação na fila não espera ninguém: abre mesmo com outra mais '
          'nova em andamento', () async {
        await repository.confirm(old.id, participantName: 'A', score: 90);

        final again = await open('tp-1');

        expect(again.id, old.id);
        expect(again.syncStatus, LocalSyncStatus.pendingSync);
      });
    });
  });

  group('findCurrent', () {
    Future<LocalAssessment?> current(String participantId, {String owner = 'user-1'}) {
      return repository.findCurrent(trainingParticipantId: participantId, ownerUserId: owner);
    }

    test('sem nada iniciado, é nula e não grava nada — abrir o checklist só lê',
        () async {
      expect(await current('tp-1'), isNull);
      expect(await db.select(db.localAssessments).get(), isEmpty);
    });

    test('devolve a avaliação em andamento do próprio dono', () async {
      final started = await open('tp-1');

      final found = await current('tp-1');

      expect(found?.id, started.id);
      expect(found?.startTime, started.startTime);
    });

    test(
        'avaliação já enviada e rascunho de outro consultor contam como não '
        'iniciada — e nada é apagado só por abrir', () async {
      final sent = await open('tp-1');
      await repository.confirm(sent.id, participantName: 'A', score: 90);
      await repository.saveSendResults({sent.id: null}, at: DateTime(2026, 9, 29, 9));
      final theirs = await open('tp-2', owner: 'user-2');

      expect(await current('tp-1'), isNull);
      expect(await current('tp-2'), isNull);
      expect((await row(sent.id)).syncStatus, LocalSyncStatus.synced);
      expect((await row(theirs.id)).ownerUserId, 'user-2');
    });

    test('avaliação na fila é devolvida, mesmo de outro consultor', () async {
      final queued = await open('tp-1', owner: 'user-2');
      await repository.confirm(queued.id, participantName: 'A', score: 90);

      expect((await current('tp-1'))?.id, queued.id);
    });

    test('rascunho sem dono passa a ser de quem abriu', () async {
      final legacy = await open('tp-1');
      await write(legacy.id, const LocalAssessmentsCompanion(ownerUserId: Value(null)));

      final found = await current('tp-1');

      expect(found?.id, legacy.id);
      expect(found?.ownerUserId, 'user-1');
      expect((await row(legacy.id)).ownerUserId, 'user-1');
    });
  });

  group('mark / unmark / watchItems', () {
    test('marca uma infração e ela aparece em watchItems', () async {
      final assessmentId = (await open('tp-1')).id;

      await repository.mark(
        localAssessmentId: assessmentId,
        infractionId: 'inf-1',
        infractionNoteId: 'note-b',
      );

      final items = await repository.watchItems(assessmentId).first;
      expect(items, hasLength(1));
      expect(items.single.infractionId, 'inf-1');
      expect(items.single.infractionNoteId, 'note-b');
    });

    test('marcar de novo a mesma infração troca a nota, sem duplicar linha', () async {
      final assessmentId = (await open('tp-1')).id;

      final first = await repository.mark(
        localAssessmentId: assessmentId,
        infractionId: 'inf-1',
        infractionNoteId: 'note-b',
      );
      final second = await repository.mark(
        localAssessmentId: assessmentId,
        infractionId: 'inf-1',
        infractionNoteId: 'note-m',
      );

      expect(second, hasLength(1));
      expect(second.single.infractionNoteId, 'note-m');
      expect(second.single.id, first.single.id,
          reason: 'o upsert atualiza a linha, não troca por outra');
      final items = await repository.watchItems(assessmentId).first;
      expect(items.single.infractionNoteId, 'note-m');
    });

    test('unmark remove a marcação da infração', () async {
      final assessmentId = (await open('tp-1')).id;
      await repository.mark(
        localAssessmentId: assessmentId,
        infractionId: 'inf-1',
        infractionNoteId: 'note-b',
      );

      await repository.unmark(localAssessmentId: assessmentId, infractionId: 'inf-1');

      expect(await repository.watchItems(assessmentId).first, isEmpty);
    });

    test('marcações de avaliações diferentes não se misturam', () async {
      final a1 = (await open('tp-1')).id;
      final a2 = (await insertDraft('tp-2')).id;

      await repository.mark(
        localAssessmentId: a1,
        infractionId: 'inf-1',
        infractionNoteId: 'note-b',
      );
      await repository.mark(
        localAssessmentId: a2,
        infractionId: 'inf-1',
        infractionNoteId: 'note-m',
      );

      expect((await repository.loadItems(a1)).single.infractionNoteId, 'note-b');
      expect((await repository.loadItems(a2)).single.infractionNoteId, 'note-m');
    });
  });

  group('setObservation', () {
    Future<String> markedAssessment() async {
      final id = (await open('tp-1')).id;
      await repository.mark(
        localAssessmentId: id,
        infractionId: 'inf-1',
        infractionNoteId: 'note-b',
      );
      return id;
    }

    test('grava a observação com trim', () async {
      final id = await markedAssessment();

      final items = await repository.setObservation(
        localAssessmentId: id,
        infractionId: 'inf-1',
        observation: '  passou no vermelho  ',
      );

      expect(items.single.observation, 'passou no vermelho');
      expect((await repository.loadItems(id)).single.observation,
          'passou no vermelho');
    });

    test('vazio, só espaços ou nulo viram nulo', () async {
      final id = await markedAssessment();
      for (final value in ['', '   \n ', null]) {
        await repository.setObservation(
          localAssessmentId: id,
          infractionId: 'inf-1',
          observation: 'algo',
        );
        final items = await repository.setObservation(
          localAssessmentId: id,
          infractionId: 'inf-1',
          observation: value,
        );
        expect(items.single.observation, isNull, reason: 'valor: "$value"');
      }
    });

    test('corta em $kAssessmentObservationMaxLength caracteres', () async {
      final id = await markedAssessment();

      final items = await repository.setObservation(
        localAssessmentId: id,
        infractionId: 'inf-1',
        observation: 'a' * 600,
      );

      expect(items.single.observation, hasLength(kAssessmentObservationMaxLength));
      expect(kAssessmentObservationMaxLength, 500);
    });

    test('sem item (infração desmarcada) não faz nada e não lança', () async {
      final id = (await open('tp-1')).id;

      final items = await repository.setObservation(
        localAssessmentId: id,
        infractionId: 'inf-1',
        observation: 'texto',
      );

      expect(items, isEmpty);
      expect(await repository.loadItems(id), isEmpty);
    });

    test('mark trocando a nota preserva a observação', () async {
      final id = await markedAssessment();
      await repository.setObservation(
        localAssessmentId: id,
        infractionId: 'inf-1',
        observation: 'texto',
      );

      final items = await repository.mark(
        localAssessmentId: id,
        infractionId: 'inf-1',
        infractionNoteId: 'note-m',
      );

      expect(items.single.infractionNoteId, 'note-m');
      expect(items.single.observation, 'texto');
    });

    test('unmark remove a linha e a observação', () async {
      final id = await markedAssessment();
      await repository.setObservation(
        localAssessmentId: id,
        infractionId: 'inf-1',
        observation: 'texto',
      );

      final items = await repository.unmark(
        localAssessmentId: id,
        infractionId: 'inf-1',
      );

      expect(items, isEmpty);
    });
  });

  group('descartar', () {
    test(
        'descartar o rascunho apaga a avaliação e as marcações — o participante '
        'volta a "não iniciada"', () async {
      final draft = await open('tp-1');
      await repository.mark(
        localAssessmentId: draft.id,
        infractionId: 'inf-1',
        infractionNoteId: 'note-b',
      );

      final discarded = await repository.discardDraft(draft.id);

      expect(discarded, isTrue);
      expect(await db.select(db.localAssessments).get(), isEmpty);
      expect(await db.select(db.localAssessmentItems).get(), isEmpty);
      expect(
        await repository.findCurrent(trainingParticipantId: 'tp-1', ownerUserId: 'user-1'),
        isNull,
      );
    });

    test('avaliação confirmada não é rascunho: descartar não apaga nada', () async {
      final queued = await open('tp-1');
      await repository.confirm(queued.id, participantName: 'Ana', score: 90);

      expect(await repository.discardDraft(queued.id), isFalse);
      expect((await row(queued.id)).syncStatus, LocalSyncStatus.pendingSync);
    });

    test(
        'descartar uma falha só apaga a avaliação em erro com o motivo pedido',
        () async {
      final refused = await open('tp-1');
      await repository.confirm(refused.id, participantName: 'Ana', score: 90);
      await repository.saveSendResults(
        {refused.id: 'recusada pelo servidor'},
        at: DateTime(2026, 9, 30, 9),
      );
      final queued = await insertDraft('tp-2');
      await repository.confirm(queued.id, participantName: 'Bia', score: 90);

      expect(
        await repository.discardFailed(refused.id, reasons: {'sem conexão'}),
        isFalse,
        reason: 'outro motivo',
      );
      expect(
        await repository.discardFailed(
          queued.id,
          reasons: {'recusada pelo servidor'},
        ),
        isFalse,
        reason: 'na fila, sem erro',
      );
      expect(
        await repository.discardFailed(
          refused.id,
          reasons: {'recusada pelo servidor'},
        ),
        isTrue,
      );
      final rows = await db.select(db.localAssessments).get();
      expect(rows.map((r) => r.id), [queued.id]);
    });

    test('descartar uma falha aceita qualquer um dos motivos pedidos',
        () async {
      final released = await open('tp-1');
      await repository.confirm(released.id, participantName: 'Ana', score: 90);
      await repository.saveSendResults(
        {released.id: 'o participante não está mais com você'},
        at: DateTime(2026, 9, 30, 9),
      );

      expect(
        await repository.discardFailed(
          released.id,
          reasons: {'recusada pelo servidor', 'o participante não está mais com você'},
        ),
        isTrue,
      );
      expect(await db.select(db.localAssessments).get(), isEmpty);
    });

    test('sem motivo nenhum pedido, nada é descartado', () async {
      final refused = await open('tp-1');
      await repository.confirm(refused.id, participantName: 'Ana', score: 90);
      await repository.saveSendResults(
        {refused.id: 'recusada pelo servidor'},
        at: DateTime(2026, 9, 30, 9),
      );

      expect(await repository.discardFailed(refused.id, reasons: const {}), isFalse);
    });

    test(
        'a recusada que foi reenviada e aceita deixou de ser recusa: descartar '
        'não a apaga', () async {
      final resent = await open('tp-1');
      await repository.confirm(resent.id, participantName: 'Ana', score: 90);
      await repository.saveSendResults(
        {resent.id: 'recusada pelo servidor'},
        at: DateTime(2026, 9, 30, 9),
      );
      // O reenvio foi aceito com o diálogo de "Descartar" ainda aberto.
      await repository.saveSendResults({resent.id: null}, at: DateTime(2026, 9, 30, 9, 5));

      expect(
        await repository.discardFailed(
          resent.id,
          reasons: {'recusada pelo servidor'},
        ),
        isFalse,
      );
      expect((await row(resent.id)).syncStatus, LocalSyncStatus.synced);
    });
  });

  group('confirm', () {
    test('grava endTime, o nome e o % da tela 1.6 e põe na fila', () async {
      final assessment = await open('tp-1');

      await repository.confirm(
        assessment.id,
        participantName: 'Ana Paula Ribeiro',
        score: 86.7,
      );

      final saved = await row(assessment.id);
      expect(saved.syncStatus, LocalSyncStatus.pendingSync);
      expect(saved.endTime, isNotNull);
      expect(saved.participantName, 'Ana Paula Ribeiro');
      expect(saved.score, 86.7);
    });
  });

  test(
      'countDrafts conta as iniciadas e não confirmadas do dono, inclusive as '
      'presas', () async {
    await insertDraft('tp-1');
    await insertDraft('tp-2', sessionId: 'sess-concluida');
    final confirmed = await insertDraft('tp-3');
    await repository.confirm(confirmed.id, participantName: 'P', score: 90);
    await insertDraft('tp-4', owner: 'user-2');

    expect(await repository.countDrafts('user-1'), 2);
    expect(await repository.countDrafts('user-2'), 1);
    expect(await repository.countDrafts('ninguem'), 0);
  });

  group('fila', () {
    test(
        'só as confirmadas e ainda não aceitas do dono, na ordem do Confirmar',
        () async {
      final draft = await insertDraft('tp-rascunho');
      final first = await insertDraft('tp-1');
      final failed = await insertDraft('tp-2');
      final second = await insertDraft('tp-3');
      final synced = await insertDraft('tp-4');
      final others = await insertDraft('tp-5', owner: 'user-2');
      for (final a in [first, failed, second, synced, others]) {
        await repository.confirm(a.id, participantName: 'P', score: 90);
      }
      // O banco guarda segundos: horários explícitos deixam a ordem certa.
      await write(first.id, LocalAssessmentsCompanion(endTime: Value(DateTime(2026, 9, 29, 8))));
      await write(failed.id, LocalAssessmentsCompanion(endTime: Value(DateTime(2026, 9, 29, 8, 5))));
      await write(second.id, LocalAssessmentsCompanion(endTime: Value(DateTime(2026, 9, 29, 8, 10))));
      await repository.saveSendResults(
        {synced.id: null, failed.id: 'sem conexão'},
        at: DateTime(2026, 9, 29, 9),
      );

      final queue = await repository.loadQueue('user-1');
      final watched = await repository.watchQueue('user-1').first;

      expect(queue.map((a) => a.id), [first.id, failed.id, second.id]);
      expect(watched.map((a) => a.id), [first.id, failed.id, second.id]);
      expect(queue.map((a) => a.id), isNot(contains(draft.id)));
    });

    test('as avaliações de uma sessão são só as do dono, em qualquer situação',
        () async {
      final draft = await open('tp-1');
      final queued = await insertDraft('tp-2');
      await repository.confirm(queued.id, participantName: 'P', score: 90);
      await open('tp-3', owner: 'user-2');
      await insertDraft('tp-4', sessionId: 'outra-sessao');

      final rows = await repository.watchSessionAssessments('sess-1', 'user-1').first;

      expect(rows.map((a) => a.id), unorderedEquals([draft.id, queued.id]));
    });

    test(
        'claimUnowned dá as avaliações sem dono a quem entrou, com o nome do '
        'participante do cache', () async {
      await seedSession();
      await db.into(db.participants).insert(
            ParticipantsCompanion.insert(
              id: 'tp-1',
              sessionId: 'sess-1',
              name: 'Ana Paula Ribeiro',
              cpf: '042.118.***-**',
              participationType: 'TEORICA_E_PRATICA',
              status: 'EM_AVALIACAO',
              cachedAt: DateTime(2026, 9, 25, 8),
            ),
          );
      // Como a Fase 4 deixou: finalizada, sem dono e sem nome.
      final legacy = await open('tp-1');
      await write(
        legacy.id,
        LocalAssessmentsCompanion(
          ownerUserId: const Value(null),
          endTime: Value(DateTime(2026, 9, 28, 10)),
          syncStatus: const Value(LocalSyncStatus.pendingSync),
        ),
      );
      final others = await open('tp-2', owner: 'user-2');

      await repository.claimUnowned('user-1');

      expect((await row(legacy.id)).ownerUserId, 'user-1');
      expect((await row(legacy.id)).participantName, 'Ana Paula Ribeiro');
      expect((await row(others.id)).ownerUserId, 'user-2');
      expect((await repository.loadQueue('user-1')).single.id, legacy.id);
    });
  });

  group('syncPayload', () {
    Future<void> seedCatalog() async {
      await db.into(db.assessmentCategories).insert(
            AssessmentCategoriesCompanion.insert(
              id: 'cat-1',
              code: 'CV',
              name: 'Controle do Veículo',
              order: 1,
            ),
          );
      for (final id in ['inf-1', 'inf-2']) {
        await db.into(db.infractions).insert(
              InfractionsCompanion.insert(
                id: id,
                categoryId: 'cat-1',
                description: 'Infração $id',
                order: 1,
              ),
            );
      }
      for (final (id, infraction) in [
        ('note-b', 'inf-1'),
        ('note-m', 'inf-1'),
        ('note-x', 'inf-2'),
      ]) {
        await db.into(db.infractionNotes).insert(
              InfractionNotesCompanion.insert(
                id: id,
                infractionId: infraction,
                noteType: 'B',
                deduction: 1,
              ),
            );
      }
    }

    test(
        'manda o formato do painel web: data de calendário, horários em UTC e '
        'só as notas que existem no catálogo, na infração marcada', () async {
      await seedSession(date: DateTime(2026, 9, 12));
      await seedCatalog();
      final assessment = await open('tp-1');
      await repository.mark(
        localAssessmentId: assessment.id,
        infractionId: 'inf-1',
        infractionNoteId: 'note-b',
      );
      // Órfã: a nota foi removida do catálogo depois da marcação.
      await repository.mark(
        localAssessmentId: assessment.id,
        infractionId: 'inf-9',
        infractionNoteId: 'note-sumiu',
      );
      // Órfã: a nota existe, mas agora é de outra infração.
      await repository.mark(
        localAssessmentId: assessment.id,
        infractionId: 'inf-2',
        infractionNoteId: 'note-m',
      );
      final start = DateTime(2026, 9, 12, 8, 30);
      final end = DateTime(2026, 9, 12, 8, 44, 7);
      await write(
        assessment.id,
        LocalAssessmentsCompanion(startTime: Value(start), endTime: Value(end)),
      );

      final payload = await repository.syncPayload([await row(assessment.id)]);

      expect(payload, [
        {
          'trainingParticipantId': 'tp-1',
          'date': '2026-09-12',
          'startTime': start.toUtc().toIso8601String(),
          'endTime': end.toUtc().toIso8601String(),
          'items': [
            {'infractionNoteId': 'note-b'},
          ],
        },
      ]);
    });

    test('observation só vai no item quando não é nula', () async {
      await seedCatalog();
      final assessment = await open('tp-1');
      await repository.mark(
        localAssessmentId: assessment.id,
        infractionId: 'inf-1',
        infractionNoteId: 'note-b',
      );
      await repository.mark(
        localAssessmentId: assessment.id,
        infractionId: 'inf-2',
        infractionNoteId: 'note-x',
      );
      await repository.setObservation(
        localAssessmentId: assessment.id,
        infractionId: 'inf-1',
        observation: 'texto',
      );

      final payload = await repository.syncPayload([await row(assessment.id)]);

      final items = (payload.single['items'] as List).cast<Map>();
      expect(items, hasLength(2));
      expect(
        items.singleWhere((i) => i['infractionNoteId'] == 'note-b'),
        {'infractionNoteId': 'note-b', 'observation': 'texto'},
      );
      expect(
        items.singleWhere((i) => i['infractionNoteId'] == 'note-x'),
        {'infractionNoteId': 'note-x'},
      );
    });

    test('cada avaliação leva só as próprias marcações', () async {
      await seedCatalog();
      final a1 = await open('tp-1');
      final a2 = await insertDraft('tp-2');
      await repository.mark(
        localAssessmentId: a1.id,
        infractionId: 'inf-1',
        infractionNoteId: 'note-b',
      );
      await repository.mark(
        localAssessmentId: a2.id,
        infractionId: 'inf-2',
        infractionNoteId: 'note-x',
      );

      final payload = await repository.syncPayload([await row(a1.id), await row(a2.id)]);

      expect(payload.map((p) => p['items']), [
        [
          {'infractionNoteId': 'note-b'},
        ],
        [
          {'infractionNoteId': 'note-x'},
        ],
      ]);
    });
  });

  group('resultado do envio', () {
    test(
        'aceita sai da fila; recusada fica com o motivo — e cada envio conta '
        'uma tentativa', () async {
      final accepted = await open('tp-1');
      final refused = await insertDraft('tp-2');
      await repository.confirm(accepted.id, participantName: 'A', score: 90);
      await repository.confirm(refused.id, participantName: 'B', score: 60);
      final at = DateTime(2026, 9, 29, 9, 15);

      await repository.saveSendResults(
        {accepted.id: null, refused.id: 'recusada pelo servidor'},
        at: at,
      );

      final ok = await row(accepted.id);
      expect(ok.syncStatus, LocalSyncStatus.synced);
      expect(ok.lastError, isNull);
      expect(ok.lastAttemptAt, at);
      expect(ok.attemptCount, 1);
      final ko = await row(refused.id);
      expect(ko.syncStatus, LocalSyncStatus.error);
      expect(ko.lastError, 'recusada pelo servidor');
      expect(ko.attemptCount, 1);
      expect((await repository.loadQueue('user-1')).map((a) => a.id), [refused.id]);
    });

    test('a última sincronização é o último envio aceito do dono', () async {
      expect(await repository.watchLastSyncedAt('user-1').first, isNull);

      final a = await open('tp-1');
      final b = await insertDraft('tp-2');
      final c = await open('tp-3', owner: 'user-2');
      final d = await insertDraft('tp-4');
      for (final x in [a, b, c, d]) {
        await repository.confirm(x.id, participantName: 'P', score: 90);
      }
      await repository.saveSendResults({a.id: null}, at: DateTime(2026, 9, 29, 9));
      await repository.saveSendResults({b.id: null}, at: DateTime(2026, 9, 29, 9, 30));
      await repository.saveSendResults({c.id: null}, at: DateTime(2026, 9, 29, 10));
      await repository.saveSendResults({d.id: 'sem conexão'}, at: DateTime(2026, 9, 29, 11));

      expect(
        await repository.watchLastSyncedAt('user-1').first,
        DateTime(2026, 9, 29, 9, 30),
      );
    });

    test('avisa quando o catálogo some e quando ele volta (Fase 8D)', () async {
      final seen = <bool>[];
      final subscription = repository.watchHasCatalog().listen(seen.add);
      addTearDown(subscription.cancel);
      await pumpEventQueue();
      expect(seen, [false]);

      await db.into(db.assessmentCategories).insert(AssessmentCategoriesCompanion.insert(
          id: 'cat-1', code: 'A', name: 'Antes', order: 1));
      await db.into(db.infractions).insert(InfractionsCompanion.insert(
          id: 'inf-1', categoryId: 'cat-1', description: 'Cinto', order: 1));
      await pumpEventQueue();
      expect(seen, [false], reason: 'sem nota, ainda não há o que avaliar');

      await db.into(db.infractionNotes).insert(InfractionNotesCompanion.insert(
          id: 'note-m', infractionId: 'inf-1', noteType: 'M', deduction: 3));
      await pumpEventQueue();
      expect(seen, [false, true]);

      await db.clearDownloadedData();
      await pumpEventQueue();
      expect(seen, [false, true, false]);
    });
  });
  group('reservas offline (atribuição sem internet)', () {
    Future<void> reserve(
      String participantId, {
      String owner = 'user-1',
      String consultant = 'c-1',
      OfflineAssignmentStatus status = OfflineAssignmentStatus.pending,
    }) {
      return db.into(db.offlineAssignments).insert(
            OfflineAssignmentsCompanion.insert(
              participantId: participantId,
              sessionId: 'sess-1',
              ownerUserId: owner,
              consultantId: consultant,
              consultantName: 'Consultor',
              participantName: 'Participante $participantId',
              status: status,
              createdAt: DateTime(2026, 12, 1, 8),
            ),
          );
    }

    Future<LocalAssessment> confirmedDraft(String participantId) async {
      final draft = await insertDraft(participantId);
      await repository.confirm(draft.id, participantName: 'P', score: 90);
      return draft;
    }

    group('um por vez', () {
      setUp(seedSession);

      Future<LocalAssessment?> other(String except) {
        return repository.findInProgressOther(
          ownerUserId: 'user-1',
          consultantId: 'c-1',
          exceptTrainingParticipantId: except,
        );
      }

      test(
          'o rascunho de quem tem reserva pendente do dono ainda bloqueia, '
          'mesmo com a linha do participante "Pendente"', () async {
        await seedParticipant('tp-1', consultant: null, status: 'PENDENTE');
        final draft = await insertDraft('tp-1');
        expect(await other('tp-2'), isNull, reason: 'sem reserva, é presa');

        await reserve('tp-1');

        expect((await other('tp-2'))?.id, draft.id);
      });

      test('vale também para a reavaliação (linha "Não recomendado")', () async {
        await seedParticipant('tp-1',
            consultant: null, status: 'NAO_RECOMENDADO');
        final draft = await insertDraft('tp-1');
        await reserve('tp-1');

        expect((await other('tp-2'))?.id, draft.id);
      });

      test('reserva recusada, de outro dono ou de outro consultor não conta',
          () async {
        await seedParticipant('tp-1', consultant: null, status: 'PENDENTE');
        await insertDraft('tp-1');

        await reserve('tp-1', status: OfflineAssignmentStatus.refused);
        expect(await other('tp-2'), isNull, reason: 'recusada');

        await db.delete(db.offlineAssignments).go();
        await reserve('tp-1', owner: 'user-2');
        expect(await other('tp-2'), isNull, reason: 'outro dono');

        await db.delete(db.offlineAssignments).go();
        await reserve('tp-1', consultant: 'c-2');
        expect(await other('tp-2'), isNull, reason: 'outro consultor');
      });

      test('a reserva não segura a avaliação da sessão que já não está em andamento',
          () async {
        await seedParticipant('tp-1', consultant: null, status: 'PENDENTE');
        await insertDraft('tp-1');
        await reserve('tp-1');
        await (db.update(db.sessions)..where((t) => t.id.equals('sess-1')))
            .write(const SessionsCompanion(status: Value('CONCLUIDO')));

        expect(await other('tp-2'), isNull);
      });

      test('watchInProgressChanges avisa quando a reserva muda', () async {
        var changes = 0;
        final subscription =
            repository.watchInProgressChanges().listen((_) => changes++);
        addTearDown(subscription.cancel);
        await pumpEventQueue();

        await reserve('tp-1');
        await pumpEventQueue();

        expect(changes, greaterThan(0));
      });
    });

    group('iniciar a avaliação apaga a recusa antiga do dono', () {
      setUp(seedSession);

      Future<OfflineAssignment?> reservationOf(String id, String owner) {
        return (db.select(db.offlineAssignments)
              ..where((t) =>
                  t.participantId.equals(id) & t.ownerUserId.equals(owner)))
            .getSingleOrNull();
      }

      test('rascunho novo: apaga a recusa do dono', () async {
        await reserve('tp-1', status: OfflineAssignmentStatus.refused);

        await open('tp-1');

        expect(await reservationOf('tp-1', 'user-1'), isNull);
      });

      test('recusa de outro dono e reserva pendente do dono não são tocadas',
          () async {
        await reserve('tp-1', owner: 'user-2', status: OfflineAssignmentStatus.refused);
        await reserve('tp-2');

        await open('tp-1');
        await open('tp-2');

        expect((await reservationOf('tp-1', 'user-2'))?.status,
            OfflineAssignmentStatus.refused);
        expect((await reservationOf('tp-2', 'user-1'))?.status,
            OfflineAssignmentStatus.pending);
      });

      test('rascunho próprio retomado: apaga a recusa do dono', () async {
        final draft = await insertDraft('tp-1');
        await reserve('tp-1', status: OfflineAssignmentStatus.refused);

        final resumed = await open('tp-1');

        expect(resumed.id, draft.id);
        expect(await reservationOf('tp-1', 'user-1'), isNull);
      });

      test('avaliação já na fila: mantém a recusa e segue segurada', () async {
        final queued = await confirmedDraft('tp-1');
        await reserve('tp-1', status: OfflineAssignmentStatus.refused);

        final again = await open('tp-1');

        expect(again.id, queued.id);
        expect((await reservationOf('tp-1', 'user-1'))?.status,
            OfflineAssignmentStatus.refused);
        expect(await repository.loadQueue('user-1'), isEmpty);
      });

      test(
          'confirmar com o participante de volta comigo apaga a recusa: a '
          'avaliação sai da espera', () async {
        // O rascunho continuou aberto: não passou pelo openDraft de novo.
        final draft = await insertDraft('tp-1');
        await seedParticipant('tp-1', consultant: 'c-1', status: 'EM_AVALIACAO');
        await reserve('tp-1', status: OfflineAssignmentStatus.refused);

        await repository.confirm(draft.id, participantName: 'Ana', score: 90);

        expect(await reservationOf('tp-1', 'user-1'), isNull);
        expect((await repository.loadQueue('user-1')).map((a) => a.id),
            [draft.id]);
      });

      test(
          'confirmar com o participante pendente, com outro, ou com a recusa '
          'de outro dono mantém a recusa', () async {
        await seedParticipant('tp-1', consultant: null, status: 'PENDENTE');
        await seedParticipant('tp-2',
            consultant: 'c-outro', status: 'EM_AVALIACAO');
        await seedParticipant('tp-3', consultant: 'c-1', status: 'EM_AVALIACAO');
        for (final id in ['tp-1', 'tp-2', 'tp-3']) {
          final draft = await insertDraft(id);
          await reserve(
            id,
            owner: id == 'tp-3' ? 'user-2' : 'user-1',
            status: OfflineAssignmentStatus.refused,
          );
          await repository.confirm(draft.id, participantName: id, score: 90);
        }

        expect(await reservationOf('tp-1', 'user-1'), isNotNull);
        expect(await reservationOf('tp-2', 'user-1'), isNotNull);
        expect(await reservationOf('tp-3', 'user-2'), isNotNull);
      });

      test('EvaluationInProgressException: a recusa fica', () async {
        await insertDraft('tp-9');
        await seedParticipant('tp-9', consultant: 'c-1', status: 'EM_AVALIACAO');
        await reserve('tp-1', status: OfflineAssignmentStatus.refused);

        await expectLater(open('tp-1'),
            throwsA(isA<EvaluationInProgressException>()));

        expect(await reservationOf('tp-1', 'user-1'), isNotNull);
      });
    });

    group('fila de envio', () {
      test(
          'loadQueue não devolve a avaliação de participante com reserva '
          'pendente ou recusada do mesmo dono; watchQueue continua mostrando',
          () async {
        final free = await confirmedDraft('tp-1');
        final held = await confirmedDraft('tp-2');
        final refused = await confirmedDraft('tp-3');
        final others = await confirmedDraft('tp-4');
        await reserve('tp-2');
        await reserve('tp-3', status: OfflineAssignmentStatus.refused);
        await reserve('tp-4', owner: 'user-2');

        final queue = await repository.loadQueue('user-1');
        final watched = await repository.watchQueue('user-1').first;

        expect(queue.map((a) => a.id), unorderedEquals([free.id, others.id]));
        expect(watched.map((a) => a.id),
            unorderedEquals([free.id, held.id, refused.id, others.id]));
      });

      test(
          'loadRefusedUnmarked: as confirmadas do dono com reserva recusada que '
          'ainda não levam o motivo', () async {
        final pending = await confirmedDraft('tp-1');
        final marked = await confirmedDraft('tp-2');
        final failed = await confirmedDraft('tp-3');
        final draft = await insertDraft('tp-4');
        final theirs = await confirmedDraft('tp-5');
        for (final id in ['tp-1', 'tp-2', 'tp-3', 'tp-4']) {
          await reserve(id, status: OfflineAssignmentStatus.refused);
        }
        await reserve('tp-5', owner: 'user-2', status: OfflineAssignmentStatus.refused);
        await repository.saveSendResults({marked.id: 'motivo'}, at: DateTime(2026, 12, 1, 9));
        await repository.saveSendResults({failed.id: 'sem conexão'}, at: DateTime(2026, 12, 1, 9));

        final found = await repository.loadRefusedUnmarked('user-1', reason: 'motivo');

        expect(found.map((a) => a.id), unorderedEquals([pending.id, failed.id]));
        expect(found.map((a) => a.id), isNot(contains(draft.id)));
        expect(found.map((a) => a.id), isNot(contains(theirs.id)));
      });
    });
  });

  group('edição de avaliação concluída (01/12/2026)', () {
    /// Uma avaliação já aceita pelo servidor e reaberta para correção.
    Future<LocalAssessment> editRow(
      String participantId, {
      String owner = 'user-1',
      int known = 2,
      String? remoteId = 'pa-1',
      DateTime? endTime,
    }) async {
      final a = await insertDraft(participantId, owner: owner);
      await repository.confirm(a.id, participantName: 'P', score: 90);
      await write(
        a.id,
        LocalAssessmentsCompanion(
          editedFromRevision: Value(known),
          remoteAssessmentId: Value(remoteId),
          syncedRevision: Value(known),
          endTime: Value(endTime ?? DateTime(2026, 9, 29, 8)),
        ),
      );
      return row(a.id);
    }

    test('loadQueue não traz linhas de edição e loadEditQueue só traz elas',
        () async {
      final normal = await insertDraft('tp-1');
      await repository.confirm(normal.id, participantName: 'P', score: 90);
      final edit = await editRow('tp-2');

      final queue = await repository.loadQueue('user-1');
      final edits = await repository.loadEditQueue('user-1');
      final watched = await repository.watchQueue('user-1').first;

      expect(queue.map((a) => a.id), [normal.id]);
      expect(edits.map((a) => a.id), [edit.id]);
      expect(watched.map((a) => a.id), unorderedEquals([normal.id, edit.id]),
          reason: 'a aba Sincronizar mostra as duas');
    });

    test('loadEditQueue é só do dono, na ordem de confirmação, sem as aceitas',
        () async {
      final second = await editRow('tp-1', endTime: DateTime(2026, 9, 29, 9));
      final first = await editRow('tp-2', endTime: DateTime(2026, 9, 29, 8));
      final done = await editRow('tp-3');
      await editRow('tp-4', owner: 'user-2');
      await repository.saveEditResult(done.id,
          newRevision: 3, at: DateTime(2026, 9, 29, 10));

      final edits = await repository.loadEditQueue('user-1');

      expect(edits.map((a) => a.id), [first.id, second.id]);
    });

    test('loadEditQueue deixa de fora o que está em erro com um dos motivos de skipReasons',
        () async {
      final refused = await editRow('tp-1');
      final network = await editRow('tp-2');
      await repository.saveSendResults(
        {refused.id: 'a avaliação mudou no servidor', network.id: 'sem conexão'},
        at: DateTime(2026, 9, 29, 9),
      );

      final all = await repository.loadEditQueue('user-1');
      final retryable = await repository.loadEditQueue(
        'user-1',
        skipReasons: {'a avaliação mudou no servidor'},
      );

      expect(all.map((a) => a.id), unorderedEquals([refused.id, network.id]));
      expect(retryable.map((a) => a.id), [network.id]);
    });

    test('loadRefusedUnmarked não pega linhas de edição', () async {
      final edit = await editRow('tp-1');
      await db.into(db.offlineAssignments).insert(
            OfflineAssignmentsCompanion.insert(
              participantId: 'tp-1',
              sessionId: 'sess-1',
              ownerUserId: 'user-1',
              consultantId: 'c-1',
              consultantName: 'Carla',
              participantName: 'P',
              status: OfflineAssignmentStatus.refused,
              createdAt: DateTime(2026, 9, 29, 8),
            ),
          );

      final found = await repository.loadRefusedUnmarked('user-1', reason: 'motivo');

      expect(found.map((a) => a.id), isNot(contains(edit.id)));
    });

    test('saveSendResults com accepted grava remoteAssessmentId e syncedRevision',
        () async {
      final a = await insertDraft('tp-1');
      await repository.confirm(a.id, participantName: 'P', score: 90);

      await repository.saveSendResults(
        {a.id: null},
        at: DateTime(2026, 9, 29, 9),
        accepted: {a.id: (assessmentId: 'pa-9', revision: 4)},
      );

      final saved = await row(a.id);
      expect(saved.syncStatus, LocalSyncStatus.synced);
      expect(saved.remoteAssessmentId, 'pa-9');
      expect(saved.syncedRevision, 4);
    });

    test('saveSendResults sem accepted, ou com falha, não mexe nos ids',
        () async {
      final ok = await insertDraft('tp-1');
      final failed = await insertDraft('tp-2');
      for (final a in [ok, failed]) {
        await repository.confirm(a.id, participantName: 'P', score: 90);
      }

      await repository.saveSendResults(
        {ok.id: null, failed.id: 'sem conexão'},
        at: DateTime(2026, 9, 29, 9),
        accepted: {failed.id: (assessmentId: 'pa-x', revision: 1)},
      );

      expect((await row(ok.id)).remoteAssessmentId, isNull);
      expect((await row(failed.id)).remoteAssessmentId, isNull,
          reason: 'só quem foi aceito guarda o id');
    });

    test('saveEditResult volta a linha para synced e limpa editedFromRevision',
        () async {
      final a = await editRow('tp-1');
      await repository.saveSendResults({a.id: 'sem conexão'},
          at: DateTime(2026, 9, 29, 9));
      final at = DateTime(2026, 9, 29, 9, 30);

      await repository.saveEditResult(a.id, newRevision: 3, at: at);

      final saved = await row(a.id);
      expect(saved.syncStatus, LocalSyncStatus.synced);
      expect(saved.syncedRevision, 3);
      expect(saved.editedFromRevision, isNull);
      expect(saved.lastError, isNull);
      expect(saved.lastAttemptAt, at);
      expect(saved.remoteAssessmentId, 'pa-1');
    });

    test('editPayload leva a revisão conhecida e as faltas do catálogo', () async {
      await db.into(db.assessmentCategories).insert(
          AssessmentCategoriesCompanion.insert(id: 'cat-1', code: 'A', name: 'Antes', order: 1));
      await db.into(db.infractions).insert(InfractionsCompanion.insert(
          id: 'inf-1', categoryId: 'cat-1', description: 'Cinto', order: 1));
      await db.into(db.infractionNotes).insert(InfractionNotesCompanion.insert(
          id: 'note-m', infractionId: 'inf-1', noteType: 'M', deduction: 3));
      final a = await editRow('tp-1', known: 5);
      await repository.mark(
          localAssessmentId: a.id, infractionId: 'inf-1', infractionNoteId: 'note-m');
      await repository.setObservation(
          localAssessmentId: a.id, infractionId: 'inf-1', observation: 'Parou');

      final saved = await row(a.id);
      final payload = await repository.editPayload(saved);

      expect(payload, {
        'knownRevision': 5,
        'startTime': saved.startTime.toUtc().toIso8601String(),
        'endTime': saved.endTime!.toUtc().toIso8601String(),
        'items': [
          {'infractionNoteId': 'note-m', 'observation': 'Parou'},
        ],
      });
    });

    test('editPayload leva o horário corrigido em UTC (02/12/2026)', () async {
      final a = await editRow('tp-1', endTime: DateTime(2026, 9, 29, 8, 45));
      await write(
        a.id,
        LocalAssessmentsCompanion(startTime: Value(DateTime(2026, 9, 29, 8, 5))),
      );

      final payload = await repository.editPayload(await row(a.id));

      expect(payload['startTime'], DateTime(2026, 9, 29, 8, 5).toUtc().toIso8601String());
      expect(payload['endTime'], DateTime(2026, 9, 29, 8, 45).toUtc().toIso8601String());
    });

    test('saveEditResult com o startTime do servidor o grava no participante, '
        'como texto exato', () async {
      await seedSession();
      await seedParticipant('tp-1');
      final a = await editRow('tp-1');

      await repository.saveEditResult(a.id,
          newRevision: 3,
          at: DateTime(2026, 9, 29, 9),
          serverStartTime: '2026-09-29T11:05:00.123Z');

      final participant = await (db.select(db.participants)
            ..where((t) => t.id.equals('tp-1')))
          .getSingle();
      expect(participant.assessmentStartTime, '2026-09-29T11:05:00.123Z');
      expect(participant.assessedAt, (await row(a.id)).endTime,
          reason: 'o fim também, senão a próxima edição baixaria de novo à toa');
    });

    test('saveEditResult sem startTime (servidor antigo) não mexe no participante',
        () async {
      await seedSession();
      await seedParticipant('tp-1');
      await (db.update(db.participants)..where((t) => t.id.equals('tp-1')))
          .write(const ParticipantsCompanion(
              assessmentStartTime: Value('2026-09-29T11:00:00.000Z')));
      final a = await editRow('tp-1');

      await repository.saveEditResult(a.id, newRevision: 3, at: DateTime(2026, 9, 29, 9));

      final participant = await (db.select(db.participants)
            ..where((t) => t.id.equals('tp-1')))
          .getSingle();
      expect(participant.assessmentStartTime, '2026-09-29T11:00:00.000Z');
    });
  });


  group('startEdit (01/12/2026)', () {
    final remote = RemoteAssessment(
      id: 'pa-1',
      revision: 4,
      startTime: DateTime.utc(2026, 9, 29, 11),
      endTime: DateTime.utc(2026, 9, 29, 12),
      score: 80,
      items: const [
        RemoteAssessmentItem(
          infractionNoteId: 'note-m',
          noteType: 'M',
          deduction: 3,
          infractionId: 'inf-1',
          infractionDescription: 'Cinto',
          infractionOrder: 1,
          categoryId: 'cat-1',
          categoryCode: 'A',
          categoryName: 'Antes',
          categoryOrder: 1,
          observation: 'Parou fora da faixa',
        ),
        RemoteAssessmentItem(
          infractionNoteId: 'note-b',
          noteType: 'B',
          deduction: 1,
          infractionId: 'inf-2',
          infractionDescription: 'Espelho',
          infractionOrder: 2,
          categoryId: 'cat-1',
          categoryCode: 'A',
          categoryName: 'Antes',
          categoryOrder: 1,
        ),
      ],
    );

    late List<String> fetched;

    /// O repositório com a leitura `by-participant` simulada.
    AssessmentRepository withRemote(Result<RemoteAssessment?> Function() result) {
      fetched = [];
      return AssessmentRepository(
        database: db,
        fetchRemoteAssessment: (participantId) async {
          fetched.add(participantId);
          return result();
        },
      );
    }

    Future<void> seedCached(
      String id, {
      String? assessmentId,
      int? revision,
      String status = 'APROVADO',
      String? startTime,
      DateTime? assessedAt,
    }) {
      return db.into(db.participants).insert(
            ParticipantsCompanion.insert(
              id: id,
              sessionId: 'sess-1',
              name: 'Participante $id',
              cpf: '042.118.***-**',
              participationType: 'TEORICA_E_PRATICA',
              status: status,
              assessmentId: Value(assessmentId),
              assessmentRevision: Value(revision),
              assessmentStartTime: Value(startTime),
              assessedAt: Value(assessedAt),
              cachedAt: DateTime(2026, 9, 12, 8),
            ),
          );
    }

    /// O cache como o download o deixa para [a]: o início como o servidor o
    /// manda (texto, com milissegundos) e o fim em `assessedAt`.
    Future<void> seedCachedLike(
      LocalAssessment a, {
      int revision = 4,
      Duration startShift = Duration.zero,
      Duration endShift = Duration.zero,
    }) =>
        seedCached(
          a.trainingParticipantId,
          assessmentId: 'pa-1',
          revision: revision,
          startTime: a.startTime
              .add(startShift)
              .add(const Duration(milliseconds: 123))
              .toUtc()
              .toIso8601String(),
          assessedAt: (a.endTime ?? a.startTime).add(endShift),
        );

    Future<EditStart> startEdit(
      AssessmentRepository repo, {
      String participant = 'tp-1',
      String owner = 'user-1',
    }) {
      return repo.startEdit(
        ownerUserId: owner,
        trainingParticipantId: participant,
        sessionId: 'sess-1',
        participantName: 'Participante $participant',
      );
    }

    /// Uma avaliação já enviada e aceita, como o sync a deixa.
    Future<LocalAssessment> syncedRow(
      String participantId, {
      String owner = 'user-1',
      String? remoteId = 'pa-1',
      int? revision = 4,
    }) async {
      final a = await insertDraft(participantId, owner: owner);
      await repository.confirm(a.id, participantName: 'P', score: 80);
      await repository.saveSendResults(
        {a.id: null},
        at: DateTime(2026, 9, 29, 9),
        accepted: remoteId == null
            ? const {}
            : {a.id: (assessmentId: remoteId, revision: revision!)},
      );
      return row(a.id);
    }

    setUp(() async {
      await seedSession(date: DateTime(2026, 9, 29));
    });

    test('avaliação na fila (pendingSync) vira draft sem mexer em editedFromRevision',
        () async {
      final a = await insertDraft('tp-1');
      await repository.confirm(a.id, participantName: 'P', score: 80);

      final result = await startEdit(repository);

      expect(result, EditStart.ready);
      final saved = await row(a.id);
      expect(saved.syncStatus, LocalSyncStatus.draft);
      expect(saved.editedFromRevision, isNull,
          reason: 'nula continua nula: segue como avaliação normal');
    });

    test('edição na fila (error) volta a draft mantendo a revisão de partida',
        () async {
      final a = await insertDraft('tp-1');
      await repository.confirm(a.id, participantName: 'P', score: 80);
      await write(a.id,
          const LocalAssessmentsCompanion(editedFromRevision: Value(3)));
      await repository.saveSendResults({a.id: 'sem conexão'},
          at: DateTime(2026, 9, 29, 9));

      final result = await startEdit(repository);

      expect(result, EditStart.ready);
      final saved = await row(a.id);
      expect(saved.syncStatus, LocalSyncStatus.draft);
      expect(saved.editedFromRevision, 3);
    });

    test('synced com ids e horário iguais ao cache vira draft com editedFromRevision = syncedRevision',
        () async {
      final a = await syncedRow('tp-1', remoteId: 'pa-1', revision: 4);
      await seedCachedLike(a);
      final repo = withRemote(() => throw StateError('não devia baixar'));

      final result = await startEdit(repo);

      expect(result, EditStart.ready);
      expect(fetched, isEmpty);
      final saved = await row(a.id);
      expect(saved.syncStatus, LocalSyncStatus.draft);
      expect(saved.editedFromRevision, 4);
      expect(saved.id, a.id, reason: 'a linha e as marcações são as mesmas');
    });

    // Antes de 02/12/2026 o "Corrigir horário" da web não subia a revisão: o
    // horário diferente do cache é o sinal de que a linha daqui está velha, e
    // mandá-la de volta desfaria a correção.
    for (final (name, start, end) in [
      ('o início', const Duration(minutes: -20), Duration.zero),
      ('o fim', Duration.zero, const Duration(minutes: 15)),
    ]) {
      test('synced com a mesma revisão mas $name diferente do cache: baixa de novo',
          () async {
        final a = await syncedRow('tp-1', remoteId: 'pa-1', revision: 4);
        await seedCachedLike(a, startShift: start, endShift: end);
        final repo = withRemote(() => Success(remote));

        final result = await startEdit(repo);

        expect(result, EditStart.ready);
        expect(fetched, ['tp-1']);
        final saved = await repository.findByParticipant('tp-1');
        expect(saved!.startTime, remote.startTime.toLocal(),
            reason: 'vale o horário do servidor');
      });
    }

    test('synced com o cache sem horário: não dá para confirmar, baixa de novo',
        () async {
      await seedCached('tp-1', assessmentId: 'pa-1', revision: 4);
      await syncedRow('tp-1', remoteId: 'pa-1', revision: 4);
      final repo = withRemote(() => Success(remote));

      expect(await startEdit(repo), EditStart.ready);
      expect(fetched, ['tp-1']);
    });

    test('ids ausentes e sem internet: needsInternet, e a linha fica como está',
        () async {
      await seedCached('tp-1', assessmentId: 'pa-1', revision: 4);
      final a = await syncedRow('tp-1', remoteId: null);
      final repo = withRemote(() => const Failure<RemoteAssessment?>(
          ApiException(message: 'Sem conexão', isNetworkError: true)));

      final result = await startEdit(repo);

      expect(result, EditStart.needsInternet);
      expect((await row(a.id)).syncStatus, LocalSyncStatus.synced);
    });

    test('ids ausentes e com internet: baixa e a revisão baixada vira a de partida',
        () async {
      await seedCached('tp-1', assessmentId: 'pa-1', revision: 4);
      final old = await syncedRow('tp-1', remoteId: null);
      final repo = withRemote(() => Success(remote));

      final result = await startEdit(repo);

      expect(result, EditStart.ready);
      expect(fetched, ['tp-1']);
      final saved = await repository.findByParticipant('tp-1');
      expect(saved!.id, isNot(old.id), reason: 'a linha antiga é substituída');
      expect(saved.syncStatus, LocalSyncStatus.draft);
      expect(saved.remoteAssessmentId, 'pa-1');
      expect(saved.syncedRevision, 4);
      expect(saved.editedFromRevision, 4);
      expect(saved.ownerUserId, 'user-1');
      expect(saved.sessionId, 'sess-1');
      expect(saved.participantName, 'Participante tp-1');
      expect(saved.score, 80);
    });

    test('sem linha local, com internet: baixa e cria a linha de edição',
        () async {
      await seedCached('tp-1', assessmentId: 'pa-1', revision: 4);
      final repo = withRemote(() => Success(remote));

      expect(await startEdit(repo), EditStart.ready);

      final saved = await repository.findByParticipant('tp-1');
      expect(saved!.editedFromRevision, 4);
    });

    test('revisão do cache mais nova que syncedRevision baixa de novo e usa a revisão baixada',
        () async {
      // O admin corrigiu as faltas pelo painel depois do envio daqui.
      await seedCached('tp-1', assessmentId: 'pa-1', revision: 5);
      await syncedRow('tp-1', remoteId: 'pa-1', revision: 4);
      final repo = withRemote(() => Success(RemoteAssessment(
            id: 'pa-1',
            revision: 5,
            startTime: remote.startTime,
            score: 60,
            items: const [],
          )));

      final result = await startEdit(repo);

      expect(result, EditStart.ready);
      expect(fetched, ['tp-1']);
      final saved = await repository.findByParticipant('tp-1');
      expect(saved!.editedFromRevision, 5);
      expect(saved.syncedRevision, 5);
      expect(await repository.loadItems(saved.id), isEmpty,
          reason: 'valem as faltas do servidor, não as antigas daqui');
    });

    test('falta baixada que o catálogo do aparelho não conhece: não abre a edição (substituiria e apagaria no servidor)',
        () async {
      await seedCached('tp-1', assessmentId: 'pa-1', revision: 4);
      await db.into(db.assessmentCategories).insert(
          AssessmentCategoriesCompanion.insert(
              id: 'cat-1', code: 'A', name: 'Antes', order: 1));
      await db.into(db.infractions).insert(InfractionsCompanion.insert(
          id: 'inf-1', categoryId: 'cat-1', description: 'Cinto', order: 1));
      await db.into(db.infractionNotes).insert(InfractionNotesCompanion.insert(
          id: 'note-a', infractionId: 'inf-1', noteType: 'M', deduction: 5));
      // `remote` traz também a note-b/inf-2, que este catálogo não tem.
      final repo = withRemote(() => Success(remote));

      final result = await startEdit(repo);

      expect(result, EditStart.unavailable);
      expect(await repository.findByParticipant('tp-1'), isNull);
    });

    test('avaliação de outro dono: baixa de novo e a linha passa a ser do dono atual',
        () async {
      await seedCached('tp-1', assessmentId: 'pa-1', revision: 4);
      final theirs = await syncedRow('tp-1', owner: 'user-2');
      final repo = withRemote(() => Success(remote));

      final result = await startEdit(repo, owner: 'user-1');

      expect(result, EditStart.ready);
      final saved = await repository.findByParticipant('tp-1');
      expect(saved!.id, isNot(theirs.id));
      expect(saved.ownerUserId, 'user-1');
    });

    test('fila não enviada de outro dono nunca é apagada: unavailable', () async {
      await seedCached('tp-1', assessmentId: 'pa-1', revision: 4);
      final theirs = await insertDraft('tp-1', owner: 'user-2');
      await repository.confirm(theirs.id, participantName: 'P', score: 80);
      final repo = withRemote(() => Success(remote));

      final result = await startEdit(repo, owner: 'user-1');

      expect(result, EditStart.unavailable);
      expect(fetched, isEmpty);
      expect((await row(theirs.id)).syncStatus, LocalSyncStatus.pendingSync);
    });

    test('baixado grava as faltas do servidor como itens locais', () async {
      await seedCached('tp-1', assessmentId: 'pa-1', revision: 4);
      final repo = withRemote(() => Success(remote));

      await startEdit(repo);

      final saved = await repository.findByParticipant('tp-1');
      final items = await repository.loadItems(saved!.id);
      expect(
        {
          for (final i in items)
            i.infractionId: (i.infractionNoteId, i.observation),
        },
        {
          'inf-1': ('note-m', 'Parou fora da faixa'),
          'inf-2': ('note-b', null),
        },
      );
    });

    test('o servidor sem avaliação, ou sem id e revisão, é unavailable e nada é gravado',
        () async {
      await seedCached('tp-1');
      var calls = 0;
      final none = withRemote(() {
        calls++;
        return const Success<RemoteAssessment?>(null);
      });
      expect(await startEdit(none), EditStart.unavailable);

      final noIds = withRemote(() => Success(RemoteAssessment(
            startTime: remote.startTime,
            items: const [],
          )));
      expect(await startEdit(noIds), EditStart.unavailable);

      expect(calls, 1);
      expect(await repository.findByParticipant('tp-1'), isNull);
    });

    test('erro do servidor que não é de rede é unavailable; de rede é needsInternet',
        () async {
      await seedCached('tp-1');
      final server = withRemote(() => const Failure<RemoteAssessment?>(
          ApiException(message: 'erro', statusCode: 500)));
      expect(await startEdit(server), EditStart.unavailable);

      final network = withRemote(() => const Failure<RemoteAssessment?>(
          ApiException(message: 'rede', isNetworkError: true, isTimeout: true)));
      expect(await startEdit(network), EditStart.needsInternet);
    });

    test('sem a leitura remota configurada, baixar não é possível', () async {
      await seedCached('tp-1');

      expect(await startEdit(repository), EditStart.needsInternet);
    });

    test('findCurrent devolve a linha de edição já aberta (é um draft)', () async {
      final a = await syncedRow('tp-1', remoteId: 'pa-1', revision: 4);
      await seedCachedLike(a);
      await startEdit(withRemote(() => throw StateError('x')));

      final current = await repository.findCurrent(
          trainingParticipantId: 'tp-1', ownerUserId: 'user-1');

      expect(current!.id, a.id);
      expect(current.editedFromRevision, 4);
    });

    test('confirmar a edição aberta a põe de volta na fila como edição',
        () async {
      final a = await syncedRow('tp-1', remoteId: 'pa-1', revision: 4);
      await seedCachedLike(a);
      await startEdit(withRemote(() => throw StateError('x')));

      await repository.confirm(a.id, participantName: 'P', score: 90);

      final saved = await row(a.id);
      expect(saved.syncStatus, LocalSyncStatus.pendingSync);
      expect(saved.editedFromRevision, 4);
      expect((await repository.loadEditQueue('user-1')).map((e) => e.id), [a.id]);
    });
  });

  group('resposta do envio com a linha reaberta para edição (revisão final, C1)', () {
    test('edição aceita enquanto o consultor reabriu a linha: continua rascunho, com a revisão nova como partida',
        () async {
      final a = await insertDraft('tp-1');
      await repository.confirm(a.id, participantName: 'P', score: 90);
      await write(
        a.id,
        const LocalAssessmentsCompanion(
          editedFromRevision: Value(2),
          remoteAssessmentId: Value('pa-1'),
          syncedRevision: Value(2),
        ),
      );
      // A resposta ainda não chegou e ele toca em "Editar avaliação" de novo.
      await repository.startEdit(
        ownerUserId: 'user-1',
        trainingParticipantId: 'tp-1',
        sessionId: 'sess-1',
        participantName: 'P',
      );

      await repository.saveEditResult(a.id, newRevision: 3, at: DateTime(2026, 9, 29, 9));

      final after = await row(a.id);
      expect(after.syncStatus, LocalSyncStatus.draft);
      expect(after.editedFromRevision, 3);
      expect(after.syncedRevision, 3);
    });

    test('avaliação aceita no /sync enquanto foi reaberta: vira edição a partir da revisão devolvida',
        () async {
      final a = await insertDraft('tp-1');
      await repository.confirm(a.id, participantName: 'P', score: 90);
      await repository.startEdit(
        ownerUserId: 'user-1',
        trainingParticipantId: 'tp-1',
        sessionId: 'sess-1',
        participantName: 'P',
      );

      await repository.saveSendResults(
        {a.id: null},
        at: DateTime(2026, 9, 29, 9),
        accepted: {a.id: (assessmentId: 'pa-9', revision: 0)},
      );

      final after = await row(a.id);
      expect(after.syncStatus, LocalSyncStatus.draft);
      expect(after.remoteAssessmentId, 'pa-9');
      expect(after.syncedRevision, 0);
      expect(after.editedFromRevision, 0);
    });

    test('falha de envio com a linha reaberta não a tira do rascunho', () async {
      final a = await insertDraft('tp-1');
      await repository.confirm(a.id, participantName: 'P', score: 90);
      await repository.startEdit(
        ownerUserId: 'user-1',
        trainingParticipantId: 'tp-1',
        sessionId: 'sess-1',
        participantName: 'P',
      );

      await repository.saveSendResults({a.id: 'sem conexão'}, at: DateTime(2026, 9, 29, 9));

      expect((await row(a.id)).syncStatus, LocalSyncStatus.draft);
    });
  });

}
