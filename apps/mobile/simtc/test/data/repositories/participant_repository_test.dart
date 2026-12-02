import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show OrderingTerm, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:simtc/data/models/cpf_lookup.dart';
import 'package:simtc/data/models/remote_assessment.dart';
import 'package:simtc/data/models/session_participant.dart';
import 'package:simtc/data/repositories/participant_repository.dart';
import 'package:simtc/data/repositories/session_consultant_repository.dart';
import 'package:simtc/data/services/api/api_client.dart';
import 'package:simtc/data/services/api/api_exception.dart';
import 'package:simtc/data/services/local/app_database.dart';
import 'package:simtc/utils/result.dart';

class _MockApiClient extends Mock implements ApiClient {}

void main() {
  late _MockApiClient api;
  late AppDatabase db;
  late ParticipantRepository repository;

  const detailPath = '/training-sessions/sess-1';

  Map<String, dynamic> participantJson(
    String id, {
    String name = 'Ana Paula Ribeiro',
    String status = 'PENDENTE',
    String participationType = 'TEORICA_E_PRATICA',
    Map<String, dynamic>? assessment,
  }) {
    return {
      'id': id,
      'participationType': participationType,
      'status': status,
      'assignedConsultantId': null,
      'participant': {'id': 'p-$id', 'name': name, 'cpf': '04211899001'},
      'assessment': assessment,
      'certificate': null,
      'assignedConsultant': null,
    };
  }

  /// Um vínculo de `consultants[]` do detalhe (`include: { consultant: true }`).
  Map<String, dynamic> consultantLink(String id, String name, {String? email}) {
    return {
      'trainingSessionId': 'sess-1',
      'consultantId': id,
      'consultant': {'id': id, 'name': name, 'email': email, 'active': true},
    };
  }

  /// O detalhe como `findTrainingSessionById` devolve (`company: true`, por
  /// isso o logo vem junto). Sem [consultants], o corpo nem traz a chave.
  Map<String, dynamic> detailJson(
    List<Map<String, dynamic>> participants, {
    List<Map<String, dynamic>>? consultants,
  }) {
    return {
      if (consultants != null) 'consultants': consultants,
      'id': 'sess-1',
      'responsibleConsultantId': 'c-resp',
      'city': 'Itabira',
      'state': 'MG',
      'date': '2026-09-23T00:00:00.000Z',
      'status': 'EM_ANDAMENTO',
      'notes': 'Pátio 3 — portaria B às 07h30.',
      'company': {
        'id': 'emp-1',
        'name': 'Bracell',
        'logoUrl': 'https://cdn.simtc/logos/bracell.png',
      },
      'course': {'id': 'cur-1', 'name': 'Direção Defensiva'},
      'participants': participants,
    };
  }

  Response<Map<String, dynamic>> ok(Map<String, dynamic> body) {
    return Response<Map<String, dynamic>>(
      requestOptions: RequestOptions(path: detailPath),
      statusCode: 200,
      data: body,
    );
  }

  Future<void> seedSession({DateTime? cachedAt}) {
    return db.into(db.sessions).insert(
          SessionsCompanion.insert(
            id: 'sess-1',
            companyName: 'Bracell',
            courseName: 'Direção Defensiva',
            city: 'Itabira',
            state: 'MG',
            status: 'PLANEJADO',
            cachedAt: cachedAt ?? DateTime(2026, 9, 22, 8),
          ),
        );
  }

  setUp(() {
    api = _MockApiClient();
    db = AppDatabase(NativeDatabase.memory());
    repository = ParticipantRepository(apiClient: api, database: db);
  });

  tearDown(() => db.close());

  group('syncSession', () {
    test(
        'o participantsSyncedAt é a hora em que o GET foi pedido, não a da '
        'escrita', () async {
      await seedSession();
      final reads = [
        DateTime(2026, 9, 30, 8, 12, 10),
        DateTime(2026, 9, 30, 8, 12, 50),
      ];
      var next = 0;
      repository = ParticipantRepository(
        apiClient: api,
        database: db,
        now: () => reads[next < reads.length - 1 ? next++ : next],
      );
      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson([participantJson('tp-1')])),
      );

      await repository.syncSession('sess-1');

      final session = await db.select(db.sessions).getSingle();
      expect(session.participantsSyncedAt, DateTime(2026, 9, 30, 8, 12, 10));
    });

    test('grava os participantes com o CPF mascarado e a avaliação', () async {
      await seedSession();
      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson([
          participantJson('tp-1'),
          participantJson(
            'tp-2',
            name: 'Juliana Freitas Costa',
            status: 'APROVADO',
            assessment: {
              'consultantId': 'c-1',
              'startTime': '2026-09-23T10:58:00.000Z',
              'endTime': '2026-09-23T11:12:00.000Z',
              'score': 86.4,
            },
          ),
        ])),
      );

      final result = await repository.syncSession('sess-1');

      expect(result.dataOrNull, 2);
      final rows = await db.select(db.participants).get();
      expect(rows, hasLength(2));
      expect(rows.every((r) => r.cpf == '042.118.***-**'), isTrue,
          reason: 'o aparelho nunca guarda o CPF inteiro');
      expect(rows.every((r) => r.email == null), isTrue);
      final juliana = rows.singleWhere((r) => r.id == 'tp-2');
      expect(juliana.score, 86.4);
      expect(juliana.assessedByConsultantId, 'c-1');
      // O drift devolve hora local; o que importa é ser o mesmo instante.
      expect(juliana.assessedAt!.toUtc(), DateTime.parse('2026-09-23T11:12:00.000Z'));
    });

    test('grava o id e a revisão da avaliação, e nulos para quem não tem', () async {
      await seedSession();
      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson([
          participantJson('tp-1'),
          participantJson(
            'tp-2',
            status: 'APROVADO',
            assessment: {
              'id': 'pa-2',
              'revision': 4,
              'consultantId': 'c-1',
              'startTime': '2026-09-23T10:58:00.000Z',
              'score': 86.4,
            },
          ),
        ])),
      );

      await repository.syncSession('sess-1');

      final rows = await db.select(db.participants).get();
      final sem = rows.singleWhere((r) => r.id == 'tp-1');
      final com = rows.singleWhere((r) => r.id == 'tp-2');
      expect(sem.assessmentId, isNull);
      expect(sem.assessmentRevision, isNull);
      expect(com.assessmentId, 'pa-2');
      expect(com.assessmentRevision, 4);
    });

    test(
        'atualiza a sessão com o detalhe, recalcula as contagens e marca o '
        'sync dos participantes, sem mexer no cachedAt da agenda', () async {
      await seedSession(cachedAt: DateTime(2026, 9, 22, 8));
      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson([
          participantJson('tp-1'),
          participantJson('tp-2', status: 'APROVADO'),
          participantJson('tp-3', status: 'NAO_RECOMENDADO'),
          participantJson('tp-4', participationType: 'SOMENTE_TEORICA'),
        ])),
      );

      await repository.syncSession('sess-1');

      final session = await db.select(db.sessions).getSingle();
      expect(session.status, 'EM_ANDAMENTO');
      expect(session.companyLogoUrl, 'https://cdn.simtc/logos/bracell.png');
      expect(session.notes, 'Pátio 3 — portaria B às 07h30.');
      expect(session.responsibleConsultantId, 'c-resp');
      expect(session.totalParticipants, 4);
      expect(session.assessableParticipants, 3);
      expect(session.assessedParticipants, 2);
      expect(session.participantsSyncedAt, isNotNull);
      expect(session.cachedAt, DateTime(2026, 9, 22, 8),
          reason: 'a idade da agenda da Home não muda por abrir uma sessão');
    });

    test('grava os consultores da sessão que vêm no detalhe', () async {
      await seedSession();
      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson(
          [participantJson('tp-1')],
          consultants: [
            consultantLink('c-resp', 'Carla Mendes', email: 'carla@sim.com'),
            consultantLink('c-2', 'Rafael Lima'),
          ],
        )),
      );

      await repository.syncSession('sess-1');

      final rows = await (db.select(db.sessionConsultants)
            ..orderBy([(t) => OrderingTerm(expression: t.name)]))
          .get();
      expect(rows.map((r) => r.sessionId), everyElement('sess-1'));
      expect(rows.map((r) => (r.consultantId, r.name, r.email)), [
        ('c-resp', 'Carla Mendes', 'carla@sim.com'),
        ('c-2', 'Rafael Lima', null),
      ]);
    });

    test('grava a categoria e o vencimento da CNH do participante', () async {
      await seedSession();
      final withCnh = participantJson('tp-1');
      (withCnh['participant'] as Map<String, dynamic>)
        ..['cnhCategory'] = 'AB'
        ..['cnhExpiration'] = '2027-03-12T00:00:00.000Z';
      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson([withCnh])),
      );

      await repository.syncSession('sess-1');

      final row = await db.select(db.participants).getSingle();
      expect(row.cnhCategory, 'AB');
      expect(row.cnhExpiration, '2027-03-12');

      final shown = await repository.watchBySession('sess-1').first;
      expect(shown.single.cnhCategory, 'AB');
      expect(shown.single.cnhExpiration, '2027-03-12');
    });

    test('o consultor que saiu da sessão no servidor sai do cache', () async {
      await seedSession();
      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson(
          const [],
          consultants: [
            consultantLink('c-resp', 'Carla Mendes'),
            consultantLink('c-2', 'Rafael Lima'),
          ],
        )),
      );
      await repository.syncSession('sess-1');

      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson(
          const [],
          consultants: [
            consultantLink('c-resp', 'Carla Mendes'),
            consultantLink('c-3', 'Tatiane Souza'),
          ],
        )),
      );
      await repository.syncSession('sess-1');

      final rows = await db.select(db.sessionConsultants).get();
      expect(rows.map((r) => r.consultantId).toSet(), {'c-resp', 'c-3'});
    });

    test('detalhe sem a lista de consultores não apaga os que estão no cache',
        () async {
      await seedSession();
      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson(
          const [],
          consultants: [consultantLink('c-resp', 'Carla Mendes')],
        )),
      );
      await repository.syncSession('sess-1');

      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson([participantJson('tp-1')])),
      );
      final result = await repository.syncSession('sess-1');

      expect(result.dataOrNull, 1);
      final rows = await db.select(db.sessionConsultants).get();
      expect(rows.map((r) => r.consultantId), ['c-resp']);
    });

    test('quem saiu da sessão no servidor sai do cache', () async {
      await seedSession();
      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson([participantJson('tp-1'), participantJson('tp-2')])),
      );
      await repository.syncSession('sess-1');

      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson([participantJson('tp-2')])),
      );
      await repository.syncSession('sess-1');

      final ids = (await db.select(db.participants).get()).map((r) => r.id);
      expect(ids, ['tp-2']);
    });

    test('resposta fora do formato vira Failure sem apagar o cache', () async {
      await seedSession();
      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson([participantJson('tp-1')])),
      );
      await repository.syncSession('sess-1');

      when(() => api.get<Map<String, dynamic>>(detailPath))
          .thenAnswer((_) async => ok(const <String, dynamic>{}));

      final result = await repository.syncSession('sess-1');

      expect(result.isFailure, isTrue);
      expect(await db.select(db.participants).get(), hasLength(1));
    });

    test('403 devolve a mensagem do backend e preserva o cache', () async {
      await seedSession();
      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson([participantJson('tp-1')])),
      );
      await repository.syncSession('sess-1');

      when(() => api.get<Map<String, dynamic>>(detailPath)).thenThrow(
        const ApiException(
          message: 'Você não tem acesso a este treinamento',
          statusCode: 403,
        ),
      );

      final result = await repository.syncSession('sess-1');

      expect(
        result,
        isA<Failure<int>>().having(
            (f) => f.message, 'message', 'Você não tem acesso a este treinamento'),
      );
      expect(await db.select(db.participants).get(), hasLength(1));
    });

    test('404 devolve a mensagem do servidor e preserva o cache', () async {
      await seedSession();
      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson([participantJson('tp-1')])),
      );
      await repository.syncSession('sess-1');

      when(() => api.get<Map<String, dynamic>>(detailPath)).thenThrow(
        const ApiException(
          message: 'Treinamento não encontrado',
          statusCode: 404,
        ),
      );

      final result = await repository.syncSession('sess-1');

      expect(
        result,
        isA<Failure<int>>()
            .having((f) => f.message, 'message', 'Treinamento não encontrado'),
      );
      expect(await db.select(db.participants).get(), hasLength(1));
    });

    test('sem rede, a mensagem diz que o cache continua na tela', () async {
      when(() => api.get<Map<String, dynamic>>(detailPath)).thenThrow(
        const ApiException(message: 'sem rede', isNetworkError: true),
      );

      final result = await repository.syncSession('sess-1');

      expect(
        result,
        isA<Failure<int>>().having((f) => f.message, 'message',
            'Não foi possível atualizar. Mostrando os dados já baixados.'),
      );
    });

    test(
        'o detalhe que chega depois de o cache ser apagado (sair da conta) não '
        'grava', () async {
      await seedSession();
      final response = Completer<Response<Map<String, dynamic>>>();
      when(() => api.get<Map<String, dynamic>>(detailPath))
          .thenAnswer((_) => response.future);

      final sync = repository.syncSession('sess-1');
      await db.clearSessionsCache();
      response.complete(ok(detailJson([participantJson('tp-1')])));

      expect(await sync, isA<Failure<int>>());
      expect(await db.select(db.sessions).get(), isEmpty);
      expect(await db.select(db.participants).get(), isEmpty);
    });
  });

  group('download velho depois de mudança aceita', () {
    late DateTime clock;
    late Completer<Response<Map<String, dynamic>>> oldGet;
    const assignPath = '/practical-assessments/assign';
    const consultantsPath = '/training-sessions/sess-1/consultants/c-2';

    Future<List<String>> cachedConsultantIds() async {
      final rows = await db.select(db.sessionConsultants).get();
      return rows.map((r) => r.consultantId).toList();
    }

    setUp(() async {
      clock = DateTime(2026, 10, 21, 9);
      repository = ParticipantRepository(
        apiClient: api,
        database: db,
        now: () => clock,
      );
      await seedSession();
      oldGet = Completer<Response<Map<String, dynamic>>>();
      // O primeiro GET fica no ar; o segundo traz o estado depois da mudança.
      var calls = 0;
      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer((_) {
        calls++;
        if (calls == 1) return oldGet.future;
        return Future.value(ok(detailJson(
          [participantJson('tp-1', status: 'EM_AVALIACAO')],
          consultants: [consultantLink('c-1', 'Carla Souza')],
        )));
      });
    });

    test('um GET pedido antes de um assign aceito não grava por cima dele',
        () async {
      when(() => api.post<Map<String, dynamic>>(assignPath,
          data: any(named: 'data'))).thenAnswer(
        (_) async => Response<Map<String, dynamic>>(
          requestOptions: RequestOptions(path: assignPath),
          statusCode: 201,
          data: {'assigned': 1},
        ),
      );

      await db.into(db.participants).insert(
            ParticipantsCompanion.insert(
              id: 'tp-1',
              sessionId: 'sess-1',
              name: 'Ana Paula Ribeiro',
              cpf: '042.118.***-**',
              participationType: 'TEORICA_E_PRATICA',
              status: 'PENDENTE',
              cachedAt: DateTime(2026, 9, 22, 8),
            ),
          );

      final older = repository.syncSession('sess-1');
      clock = clock.add(const Duration(seconds: 5));
      await repository.assign('tp-1',
          consultantId: 'c-1', consultantName: 'Carla Souza');
      clock = clock.add(const Duration(seconds: 5));
      await repository.syncSession('sess-1');

      oldGet.complete(ok(detailJson(
        [participantJson('tp-1')],
        consultants: [consultantLink('c-1', 'Carla Souza'), consultantLink('c-2', 'Rafael Lima')],
      )));
      final olderResult = await older;

      expect(olderResult.isSuccess, isTrue);
      final row = await db.select(db.participants).getSingle();
      expect(row.status, 'EM_AVALIACAO');
      expect(await cachedConsultantIds(), ['c-1']);
    });

    test('o mesmo vale para a remoção de consultor aceita', () async {
      final consultants = SessionConsultantRepository(
        apiClient: api,
        database: db,
        onSessionChanged: repository.markSessionChanged,
      );
      when(() => api.delete<Map<String, dynamic>>(consultantsPath)).thenAnswer(
        (_) async => Response<Map<String, dynamic>>(
          requestOptions: RequestOptions(path: consultantsPath),
          statusCode: 200,
          data: {
            'responsibleConsultantId': 'c-resp',
            'consultants': [consultantLink('c-1', 'Carla Souza')],
          },
        ),
      );

      final older = repository.syncSession('sess-1');
      clock = clock.add(const Duration(seconds: 5));
      await consultants.remove('sess-1', 'c-2');
      clock = clock.add(const Duration(seconds: 5));
      await repository.syncSession('sess-1');

      oldGet.complete(ok(detailJson(
        [participantJson('tp-1')],
        consultants: [consultantLink('c-1', 'Carla Souza'), consultantLink('c-2', 'Rafael Lima')],
      )));
      await older;

      expect(await cachedConsultantIds(), ['c-1']);
    });

    test('um GET pedido depois da mudança grava normalmente', () async {
      repository.markSessionChanged('sess-1');
      clock = clock.add(const Duration(seconds: 5));
      oldGet.complete(ok(detailJson(
        [participantJson('tp-1', status: 'EM_AVALIACAO')],
      )));

      final result = await repository.syncSession('sess-1');

      expect(result.isSuccess, isTrue);
      final row = await db.select(db.participants).getSingle();
      expect(row.status, 'EM_AVALIACAO');
    });
  });

  test('watchBySession traz só os participantes da sessão pedida', () async {
    await seedSession();
    await db.into(db.sessions).insert(
          SessionsCompanion.insert(
            id: 'sess-2',
            companyName: 'Suzano',
            courseName: 'Empilhadeira',
            city: 'Bauru',
            state: 'SP',
            status: 'PLANEJADO',
            cachedAt: DateTime(2026, 9, 22, 8),
          ),
        );
    Future<void> insert(String id, String sessionId, String name) {
      return db.into(db.participants).insert(
            ParticipantsCompanion.insert(
              id: id,
              sessionId: sessionId,
              name: name,
              cpf: '042.118.***-**',
              participationType: 'TEORICA_E_PRATICA',
              status: 'PENDENTE',
              cachedAt: DateTime(2026, 9, 22, 8),
            ),
          );
    }

    await insert('tp-b', 'sess-1', 'Bruno');
    await insert('tp-a', 'sess-1', 'Ana');
    await insert('tp-x', 'sess-2', 'Xavier');

    final list = await repository.watchBySession('sess-1').first;

    expect(list.map((p) => p.name), ['Ana', 'Bruno']);
  });

  group('watchParticipant', () {
    test('traz o participante do cache pelo id', () async {
      await seedSession();
      await db.into(db.participants).insert(
            ParticipantsCompanion.insert(
              id: 'tp-1',
              sessionId: 'sess-1',
              name: 'Carlos Eduardo Nunes',
              cpf: '187.443.***-**',
              participationType: 'TEORICA_E_PRATICA',
              status: 'PENDENTE',
              cachedAt: DateTime(2026, 9, 22, 8),
            ),
          );

      final participant = await repository.watchParticipant('tp-1').first;

      expect(participant?.name, 'Carlos Eduardo Nunes');
    });

    test('emite nulo se o participante não estiver no aparelho', () async {
      final participant = await repository.watchParticipant('tp-inexistente').first;

      expect(participant, isNull);
    });
  });

  group('findParticipant', () {
    test('lê uma vez o participante do cache — nulo se não está no aparelho',
        () async {
      await seedSession();
      await db.into(db.participants).insert(
            ParticipantsCompanion.insert(
              id: 'tp-1',
              sessionId: 'sess-1',
              name: 'Carlos Eduardo Nunes',
              cpf: '187.443.***-**',
              participationType: 'TEORICA_E_PRATICA',
              status: 'PENDENTE',
              cachedAt: DateTime(2026, 9, 22, 8),
            ),
          );

      expect((await repository.findParticipant('tp-1'))?.name, 'Carlos Eduardo Nunes');
      expect(await repository.findParticipant('tp-inexistente'), isNull);
    });
  });

  group('assign', () {
    const assignPath = '/practical-assessments/assign';

    Future<void> seedPending() async {
      await seedSession();
      await db.into(db.participants).insert(
            ParticipantsCompanion.insert(
              id: 'tp-1',
              sessionId: 'sess-1',
              name: 'Carlos Eduardo Nunes',
              cpf: '187.443.***-**',
              participationType: 'TEORICA_E_PRATICA',
              status: 'PENDENTE',
              cachedAt: DateTime(2026, 9, 22, 8),
            ),
          );
    }

    test('reserva no backend e já marca a linha local como minha', () async {
      await seedPending();
      when(() => api.post<Map<String, dynamic>>(assignPath,
          data: any(named: 'data'))).thenAnswer(
        (_) async => Response<Map<String, dynamic>>(
          requestOptions: RequestOptions(path: assignPath),
          statusCode: 201,
          data: {'assigned': 1},
        ),
      );

      final result = await repository.assign(
        'tp-1',
        consultantId: 'c-1',
        consultantName: 'Carla Souza',
      );

      expect(result.isSuccess, isTrue);
      final sent = verify(() => api.post<Map<String, dynamic>>(assignPath,
          data: captureAny(named: 'data'))).captured.single;
      expect(sent, {
        'participantIds': ['tp-1'],
      });
      final row = await db.select(db.participants).getSingle();
      expect(row.status, ParticipantStatus.emAvaliacao.wireValue);
      expect(row.assignedConsultantId, 'c-1');
      expect(row.assignedConsultantName, 'Carla Souza');
    });

    test('409 devolve o motivo do conflito e não mexe na linha local', () async {
      await seedPending();
      when(() => api.post<Map<String, dynamic>>(assignPath,
          data: any(named: 'data'))).thenThrow(
        const ApiException(
          message:
              'Um ou mais participantes já estão em avaliação com outro consultor',
          statusCode: 409,
        ),
      );

      final result = await repository.assign(
        'tp-1',
        consultantId: 'c-1',
        consultantName: 'Carla Souza',
      );

      expect(
        result,
        isA<Failure<AssignOutcome>>().having((f) => f.message, 'message',
            'Um ou mais participantes já estão em avaliação com outro consultor'),
      );
      final row = await db.select(db.participants).getSingle();
      expect(row.status, 'PENDENTE');
    });

    test('sem rede, a mensagem de falta de conexão e a linha local não muda',
        () async {
      await seedPending();
      when(() => api.post<Map<String, dynamic>>(assignPath,
          data: any(named: 'data'))).thenThrow(
        const ApiException(message: 'Sem conexão', isNetworkError: true),
      );

      final result = await repository.assign(
        'tp-1',
        consultantId: 'c-1',
        consultantName: 'Carla Souza',
      );

      expect(
        result,
        isA<Failure<AssignOutcome>>()
            .having((f) => f.message, 'message', 'Sem conexão'),
      );
      final row = await db.select(db.participants).getSingle();
      expect(row.status, 'PENDENTE');
      expect(row.assignedConsultantId, isNull);
    });

    test('404 vira a mensagem genérica de atribuir', () async {
      await seedPending();
      when(() => api.post<Map<String, dynamic>>(assignPath,
          data: any(named: 'data'))).thenThrow(
        const ApiException(message: 'Treinamento não encontrado', statusCode: 404),
      );

      final result = await repository.assign(
        'tp-1',
        consultantId: 'c-1',
        consultantName: 'Carla Souza',
      );

      expect(
        result,
        isA<Failure<AssignOutcome>>().having((f) => f.message, 'message',
            'Não foi possível atribuir o participante. Tente de novo.'),
      );
    });

    test('erro inesperado do servidor vira uma mensagem genérica', () async {
      await seedPending();
      when(() => api.post<Map<String, dynamic>>(assignPath,
          data: any(named: 'data'))).thenThrow(
        const ApiException(message: 'Internal server error', statusCode: 500),
      );

      final result = await repository.assign(
        'tp-1',
        consultantId: 'c-1',
        consultantName: 'Carla Souza',
      );

      expect(
        result,
        isA<Failure<AssignOutcome>>().having((f) => f.message, 'message',
            'Não foi possível atribuir o participante. Tente de novo.'),
      );
    });
  });

  group('reserva offline', () {
    const assignPath = '/practical-assessments/assign';
    const unassignPath = '/practical-assessments/unassign';
    const startMs = '2026-11-20T13:05:00.123Z';
    const noNetwork = ApiException(message: 'Sem conexão', isNetworkError: true);

    late String? userId;

    setUp(() {
      userId = 'u-1';
      repository = ParticipantRepository(
        apiClient: api,
        database: db,
        currentUserId: () => userId,
      );
    });

    Future<void> seed({
      String sessionStatus = 'EM_ANDAMENTO',
      String participationType = 'TEORICA_E_PRATICA',
      String status = 'PENDENTE',
      String? assignedConsultantId,
      String? assessmentStartTime,
      double? score,
    }) async {
      await db.into(db.sessions).insert(
            SessionsCompanion.insert(
              id: 'sess-1',
              companyName: 'Bracell',
              courseName: 'Direção Defensiva',
              city: 'Itabira',
              state: 'MG',
              status: sessionStatus,
              cachedAt: DateTime(2026, 9, 22, 8),
            ),
          );
      await db.into(db.participants).insert(
            ParticipantsCompanion.insert(
              id: 'tp-1',
              sessionId: 'sess-1',
              name: 'Carlos Eduardo Nunes',
              cpf: '187.443.***-**',
              participationType: participationType,
              status: status,
              assignedConsultantId: Value(assignedConsultantId),
              score: Value(score),
              assessmentStartTime: Value(assessmentStartTime),
              cachedAt: DateTime(2026, 9, 22, 8),
            ),
          );
    }

    Future<void> seedReservation({
      String owner = 'u-1',
      OfflineAssignmentStatus status = OfflineAssignmentStatus.pending,
      String consultantId = 'c-1',
    }) {
      return db.into(db.offlineAssignments).insert(
            OfflineAssignmentsCompanion.insert(
              participantId: 'tp-1',
              sessionId: 'sess-1',
              ownerUserId: owner,
              consultantId: consultantId,
              consultantName: 'Carla Souza',
              participantName: 'Carlos Eduardo Nunes',
              status: status,
              refusalCode: status == OfflineAssignmentStatus.refused
                  ? const Value('TAKEN')
                  : const Value.absent(),
              attemptCount: const Value(2),
              createdAt: DateTime(2026, 9, 22, 9),
            ),
          );
    }

    void networkDown() {
      when(() => api.post<Map<String, dynamic>>(assignPath,
          data: any(named: 'data'))).thenThrow(noNetwork);
    }

    Future<Result<AssignOutcome>> assign() => repository.assign(
          'tp-1',
          consultantId: 'c-1',
          consultantName: 'Carla Souza',
        );

    Future<List<OfflineAssignment>> reservations() =>
        db.select(db.offlineAssignments).get();

    test('online: devolve confirmed e o pedido é o de sempre', () async {
      await seed();
      when(() => api.post<Map<String, dynamic>>(assignPath,
          data: any(named: 'data'))).thenAnswer(
        (_) async => Response<Map<String, dynamic>>(
          requestOptions: RequestOptions(path: assignPath),
          statusCode: 201,
          data: {'assigned': 1},
        ),
      );

      final result = await assign();

      expect(result.dataOrNull, AssignOutcome.confirmed);
      final sent = verify(() => api.post<Map<String, dynamic>>(assignPath,
          data: captureAny(named: 'data'))).captured.single;
      expect(sent, {
        'participantIds': ['tp-1'],
      });
      expect(await reservations(), isEmpty);
    });

    test('online com sucesso apaga a reserva antiga do próprio usuário',
        () async {
      await seed();
      await seedReservation(status: OfflineAssignmentStatus.refused);
      when(() => api.post<Map<String, dynamic>>(assignPath,
          data: any(named: 'data'))).thenAnswer(
        (_) async => Response<Map<String, dynamic>>(
          requestOptions: RequestOptions(path: assignPath),
          statusCode: 201,
          data: {'assigned': 1},
        ),
      );

      await assign();

      expect(await reservations(), isEmpty);
    });

    test(
        'online com sucesso não apaga a reserva de outro dono do aparelho',
        () async {
      await seed();
      await seedReservation(owner: 'u-2');
      when(() => api.post<Map<String, dynamic>>(assignPath,
          data: any(named: 'data'))).thenAnswer(
        (_) async => Response<Map<String, dynamic>>(
          requestOptions: RequestOptions(path: assignPath),
          statusCode: 201,
          data: {'assigned': 1},
        ),
      );

      await assign();

      expect((await reservations()).single.ownerUserId, 'u-2');
    });

    test(
        'sem rede com PENDENTE e sessão em andamento: reserva sem known e a '
        'lista mostra o participante comigo', () async {
      await seed();
      networkDown();

      final result = await assign();

      expect(result.dataOrNull, AssignOutcome.pendingOffline);
      final row = (await reservations()).single;
      expect(row.participantId, 'tp-1');
      expect(row.sessionId, 'sess-1');
      expect(row.ownerUserId, 'u-1');
      expect(row.consultantId, 'c-1');
      expect(row.consultantName, 'Carla Souza');
      expect(row.participantName, 'Carlos Eduardo Nunes');
      expect(row.knownAssessmentStartTime, isNull);
      expect(row.status, OfflineAssignmentStatus.pending);
      expect(row.createdAt, isNotNull);

      final shown = (await repository.watchBySession('sess-1').first).single;
      expect(shown.status, ParticipantStatus.emAvaliacao);
      expect(shown.isWith('c-1'), isTrue);
      expect(shown.assignedConsultantName, 'Carla Souza');
      expect(shown.offlinePending, isTrue);
      // A linha do cache não é tocada: a sobreposição vem da reserva.
      final raw = await db.select(db.participants).getSingle();
      expect(raw.status, 'PENDENTE');
    });

    test(
        'sem rede com NAO_RECOMENDADO e assessmentStartTime: o known é a '
        'string idêntica e o score continua na sobreposição', () async {
      await seed(
        status: 'NAO_RECOMENDADO',
        score: 55,
        assessmentStartTime: startMs,
      );
      networkDown();

      final result = await assign();

      expect(result.dataOrNull, AssignOutcome.pendingOffline);
      expect((await reservations()).single.knownAssessmentStartTime, startMs);
      final shown = await repository.findParticipant('tp-1');
      expect(shown!.status, ParticipantStatus.emAvaliacao);
      expect(shown.score, 55);
      expect(shown.hasPreviousAssessment, isTrue);
      expect(shown.offlinePending, isTrue);
    });

    for (final c in <(String, Future<void> Function())>[
      (
        'NAO_RECOMENDADO sem assessmentStartTime',
        () => seed(status: 'NAO_RECOMENDADO', score: 55),
      ),
      ('sessão PLANEJADO', () => seed(sessionStatus: 'PLANEJADO')),
      ('sessão CONCLUIDO', () => seed(sessionStatus: 'CONCLUIDO')),
      (
        'SOMENTE_TEORICA',
        () => seed(participationType: 'SOMENTE_TEORICA'),
      ),
      (
        'EM_AVALIACAO com outro consultor',
        () => seed(status: 'EM_AVALIACAO', assignedConsultantId: 'c-outro'),
      ),
      (
        'EM_AVALIACAO comigo',
        () => seed(status: 'EM_AVALIACAO', assignedConsultantId: 'c-1'),
      ),
      ('APROVADO', () => seed(status: 'APROVADO', score: 90)),
    ]) {
      test('sem rede com ${c.$1}: falha de rede e nada é gravado', () async {
        await c.$2();
        networkDown();

        final result = await assign();

        expect(
          result,
          isA<Failure<AssignOutcome>>()
              .having((f) => f.message, 'message', 'Sem conexão'),
        );
        expect(await reservations(), isEmpty);
      });
    }

    for (final status in [404, 500]) {
      test('$status com participante reservável: falha e nada é gravado',
          () async {
        await seed();
        when(() => api.post<Map<String, dynamic>>(assignPath,
                data: any(named: 'data')))
            .thenThrow(ApiException(message: 'erro', statusCode: status));

        final result = await assign();

        expect(result, isA<Failure<AssignOutcome>>());
        expect(await reservations(), isEmpty);
      });
    }

    test('watchParticipant mostra a sobreposição da reserva pendente',
        () async {
      await seed(status: 'NAO_RECOMENDADO', score: 55);
      await seedReservation();

      final shown = await repository.watchParticipant('tp-1').first;

      expect(shown!.status, ParticipantStatus.emAvaliacao);
      expect(shown.isWith('c-1'), isTrue);
      expect(shown.score, 55);
      expect(shown.offlinePending, isTrue);
    });

    test('sem rede e sem usuário logado: não há saída offline', () async {
      await seed();
      userId = null;
      networkDown();

      final result = await assign();

      expect(result, isA<Failure<AssignOutcome>>());
      expect(await reservations(), isEmpty);
    });

    test('sem rede com o participante fora do cache: falha de rede', () async {
      await seedSession();
      networkDown();

      final result = await assign();

      expect(result, isA<Failure<AssignOutcome>>());
      expect(await reservations(), isEmpty);
    });

    test('409 devolve o motivo e nada é gravado', () async {
      await seed();
      when(() => api.post<Map<String, dynamic>>(assignPath,
          data: any(named: 'data'))).thenThrow(
        const ApiException(message: 'Já está com outro', statusCode: 409),
      );

      final result = await assign();

      expect(
        result,
        isA<Failure<AssignOutcome>>()
            .having((f) => f.message, 'message', 'Já está com outro'),
      );
      expect(await reservations(), isEmpty);
    });

    test('reserva de outro dono do aparelho não é sobrescrita', () async {
      await seed();
      await seedReservation(owner: 'u-2', consultantId: 'c-2');
      networkDown();

      final result = await assign();

      expect(
        result,
        isA<Failure<AssignOutcome>>()
            .having((f) => f.message, 'message', 'Sem conexão'),
      );
      final row = (await reservations()).single;
      expect(row.ownerUserId, 'u-2');
      expect(row.consultantId, 'c-2');
    });

    test('reserva própria recusada é trocada pela nova pendente', () async {
      await seed();
      await seedReservation(status: OfflineAssignmentStatus.refused);
      networkDown();

      final result = await assign();

      expect(result.dataOrNull, AssignOutcome.pendingOffline);
      final row = (await reservations()).single;
      expect(row.status, OfflineAssignmentStatus.pending);
      expect(row.refusalCode, isNull);
      expect(row.attemptCount, 0);
    });

    test('reserva própria pendente: atribuir de novo é idempotente', () async {
      await seed();
      await seedReservation();
      networkDown();

      final result = await assign();

      expect(result.dataOrNull, AssignOutcome.pendingOffline);
      final row = (await reservations()).single;
      expect(row.attemptCount, 2);
      expect(row.createdAt, DateTime(2026, 9, 22, 9));
    });

    test('syncSession com reserva pendente: a sobreposição continua', () async {
      await seed();
      await seedReservation();
      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson([participantJson('tp-1')])),
      );

      await repository.syncSession('sess-1');

      final shown = (await repository.watchBySession('sess-1').first).single;
      expect(shown.status, ParticipantStatus.emAvaliacao);
      expect(shown.offlinePending, isTrue);
      expect((await db.select(db.participants).getSingle()).status, 'PENDENTE');
    });

    test('syncSession guarda assessment.startTime com milissegundos intactos',
        () async {
      await seedSession();
      when(() => api.get<Map<String, dynamic>>(detailPath)).thenAnswer(
        (_) async => ok(detailJson([
          participantJson(
            'tp-1',
            status: 'NAO_RECOMENDADO',
            assessment: {
              'consultantId': 'c-1',
              'score': 55.0,
              'startTime': startMs,
              'endTime': '2026-11-20T13:30:00.000Z',
            },
          ),
        ])),
      );

      await repository.syncSession('sess-1');

      expect((await db.select(db.participants).getSingle()).assessmentStartTime,
          startMs);
      final shown = (await repository.watchBySession('sess-1').first).single;
      expect(shown.assessmentStartTime, startMs);
    });

    test('reserva de outro dono não sobrepõe', () async {
      await seed();
      await seedReservation(owner: 'u-2');

      final shown = (await repository.watchBySession('sess-1').first).single;
      expect(shown.status, ParticipantStatus.pendente);
      expect(shown.offlinePending, isFalse);
      expect((await repository.findParticipant('tp-1'))!.offlinePending,
          isFalse);
    });

    test('reserva recusada não sobrepõe', () async {
      await seed();
      await seedReservation(status: OfflineAssignmentStatus.refused);

      final shown = await repository.watchParticipant('tp-1').first;
      expect(shown!.status, ParticipantStatus.pendente);
    });

    test('sem usuário logado nenhuma reserva sobrepõe', () async {
      await seed();
      await seedReservation();
      userId = null;

      final shown = (await repository.watchBySession('sess-1').first).single;
      expect(shown.status, ParticipantStatus.pendente);
    });

    test('unassign com reserva pendente é local: sem rede, apaga a reserva',
        () async {
      await seed();
      await seedReservation();

      final result = await repository.unassign('tp-1');

      expect(result.isSuccess, isTrue);
      expect(await reservations(), isEmpty);
      verifyNever(() => api.post<Map<String, dynamic>>(unassignPath,
          data: any(named: 'data')));
      final shown = await repository.findParticipant('tp-1');
      expect(shown!.status, ParticipantStatus.pendente);
    });

    test('unassign com reserva própria recusada segue para a rede', () async {
      await seed(status: 'EM_AVALIACAO', assignedConsultantId: 'c-1');
      await seedReservation(status: OfflineAssignmentStatus.refused);
      when(() => api.post<Map<String, dynamic>>(unassignPath,
          data: any(named: 'data'))).thenAnswer(
        (_) async => Response<Map<String, dynamic>>(
          requestOptions: RequestOptions(path: unassignPath),
          statusCode: 201,
          data: {'unassigned': 1},
        ),
      );

      final result = await repository.unassign('tp-1');

      expect(result.isSuccess, isTrue);
      verify(() => api.post<Map<String, dynamic>>(unassignPath,
          data: any(named: 'data'))).called(1);
      expect((await reservations()).single.status,
          OfflineAssignmentStatus.refused);
    });

    test('unassign sem reserva própria pendente segue para a rede', () async {
      await seed(status: 'EM_AVALIACAO', assignedConsultantId: 'c-1');
      await seedReservation(owner: 'u-2');
      when(() => api.post<Map<String, dynamic>>(unassignPath,
          data: any(named: 'data'))).thenAnswer(
        (_) async => Response<Map<String, dynamic>>(
          requestOptions: RequestOptions(path: unassignPath),
          statusCode: 201,
          data: {'unassigned': 1},
        ),
      );

      final result = await repository.unassign('tp-1');

      expect(result.isSuccess, isTrue);
      verify(() => api.post<Map<String, dynamic>>(unassignPath,
          data: any(named: 'data'))).called(1);
      expect((await reservations()).single.ownerUserId, 'u-2');
    });

    test(
        'confirmOfflineAssignment: a linha vira minha sem passar por pendente '
        'e a reserva some', () async {
      await seed();
      await seedReservation();
      final emissions = <List<SessionParticipant>>[];
      final sub = repository.watchBySession('sess-1').listen(emissions.add);
      await pumpEventQueue();
      expect(emissions.last.single.offlinePending, isTrue);

      final confirmed = await repository.confirmOfflineAssignment('tp-1', ownerUserId: 'u-1');
      await pumpEventQueue();
      await sub.cancel();

      expect(confirmed, isTrue);
      for (final emission in emissions) {
        expect(emission.single.status, ParticipantStatus.emAvaliacao);
      }
      final last = emissions.last.single;
      expect(last.isWith('c-1'), isTrue);
      expect(last.assignedConsultantName, 'Carla Souza');
      expect(last.offlinePending, isFalse);
      expect(await reservations(), isEmpty);
      final raw = await db.select(db.participants).getSingle();
      expect(raw.status, 'EM_AVALIACAO');
      expect(raw.assignedConsultantId, 'c-1');
    });

    test(
        'confirmOfflineAssignment devolve false e não grava se a reserva não '
        'existe mais como pendente', () async {
      await seed();

      expect(await repository.confirmOfflineAssignment('tp-1', ownerUserId: 'u-1'), isFalse);
      expect((await db.select(db.participants).getSingle()).status, 'PENDENTE');

      await seedReservation(status: OfflineAssignmentStatus.refused);
      expect(await repository.confirmOfflineAssignment('tp-1', ownerUserId: 'u-1'), isFalse);
      expect((await db.select(db.participants).getSingle()).status, 'PENDENTE');
      expect((await reservations()).single.status,
          OfflineAssignmentStatus.refused);
    });

    test(
        'confirmOfflineAssignment marca a sessão: um GET em voo não desfaz, '
        'mesmo sem a linha do participante no cache', () async {
      await seed();
      await seedReservation();
      var clock = DateTime(2026, 12, 1, 10);
      repository = ParticipantRepository(
        apiClient: api,
        database: db,
        now: () => clock,
        currentUserId: () => userId,
      );
      final reply = Completer<Response<Map<String, dynamic>>>();
      when(() => api.get<Map<String, dynamic>>(detailPath))
          .thenAnswer((_) => reply.future);

      final syncing = repository.syncSession('sess-1');
      clock = DateTime(2026, 12, 1, 10, 1);
      // O participante saiu do cache (o GET abaixo é de antes da confirmação).
      await (db.delete(db.participants)..where((t) => t.id.equals('tp-1')))
          .go();
      expect(await repository.confirmOfflineAssignment('tp-1', ownerUserId: 'u-1'), isTrue);
      reply.complete(ok(detailJson([participantJson('tp-1')])));
      final result = await syncing;

      expect(result.isSuccess, isTrue);
      // Não gravou o GET antigo: a lista continua como estava, sem ele.
      expect(await db.select(db.participants).get(), isEmpty);
    });

    test(
        'confirmOfflineAssignment e a resposta de um GET mais antigo no mesmo '
        'turno: a linha termina em avaliação comigo', () async {
      await seed();
      await seedReservation();
      var clock = DateTime(2026, 12, 1, 10);
      repository = ParticipantRepository(
        apiClient: api,
        database: db,
        now: () => clock,
        currentUserId: () => userId,
      );
      final reply = Completer<Response<Map<String, dynamic>>>();
      when(() => api.get<Map<String, dynamic>>(detailPath))
          .thenAnswer((_) => reply.future);

      final syncing = repository.syncSession('sess-1');
      clock = DateTime(2026, 12, 1, 10, 1);
      final confirming = repository.confirmOfflineAssignment('tp-1', ownerUserId: 'u-1');
      reply.complete(ok(detailJson([participantJson('tp-1')])));
      final result = await syncing;
      expect(await confirming, isTrue);

      expect(result.isSuccess, isTrue);
      final raw = await db.select(db.participants).getSingle();
      expect(raw.status, 'EM_AVALIACAO');
      expect(raw.assignedConsultantId, 'c-1');
      expect(await reservations(), isEmpty);
    });

    test('refuseOfflineAssignment guarda código e texto; false se não pendente',
        () async {
      await seed();
      await seedReservation();

      final refused = await repository.refuseOfflineAssignment(
        'tp-1', ownerUserId: 'u-1',
        code: 'TAKEN',
        message: 'Outro consultor ficou com este participante.',
      );
      expect(refused, isTrue);
      final row = (await reservations()).single;
      expect(row.status, OfflineAssignmentStatus.refused);
      expect(row.refusalCode, 'TAKEN');
      expect(
          row.refusalMessage, 'Outro consultor ficou com este participante.');

      final again = await repository.refuseOfflineAssignment('tp-1', ownerUserId: 'u-1',
          code: 'OUTRO', message: 'x');
      expect(again, isFalse);
      expect((await reservations()).single.refusalCode, 'TAKEN');
      expect(
        await repository.refuseOfflineAssignment('tp-9', ownerUserId: 'u-1',
            code: 'A', message: 'x'),
        isFalse,
      );
    });

    test('dismissRefusedAssignment só apaga reserva recusada', () async {
      await seed();
      await seedReservation();

      await repository.dismissRefusedAssignment('tp-1');
      expect(await reservations(), hasLength(1));

      await repository.refuseOfflineAssignment('tp-1', ownerUserId: 'u-1',
          code: 'TAKEN', message: 'x');
      await repository.dismissRefusedAssignment('tp-1');
      expect(await reservations(), isEmpty);
    });

    test('loadPendingAssignments e watchOfflineAssignments filtram pelo dono',
        () async {
      await seed();
      await seedReservation();

      final pending = await repository.loadPendingAssignments('u-1');
      expect(pending.single.participantId, 'tp-1');
      expect(await repository.loadPendingAssignments('u-2'), isEmpty);

      await repository.refuseOfflineAssignment('tp-1', ownerUserId: 'u-1',
          code: 'TAKEN', message: 'x');
      expect(await repository.loadPendingAssignments('u-1'), isEmpty);
      final watched = await repository.watchOfflineAssignments('u-1').first;
      expect(watched.single.status, OfflineAssignmentStatus.refused);
      expect(await repository.watchOfflineAssignments('u-2').first, isEmpty);
    });

    test('recordAssignmentAttempt guarda a hora e conta a tentativa', () async {
      await seed();
      await seedReservation();
      final at = DateTime(2026, 12, 1, 11);

      await repository.recordAssignmentAttempt('tp-1', at, ownerUserId: 'u-1');

      final row = (await reservations()).single;
      expect(row.lastAttemptAt, at);
      expect(row.attemptCount, 3);
      // Participante sem reserva: não faz nada.
      await repository.recordAssignmentAttempt('tp-9', at, ownerUserId: 'u-1');
    });

    test('confirm, refuse e registro de tentativa não tocam reserva de outro dono',
        () async {
      await seed();
      await seedReservation(owner: 'u-2');

      expect(
          await repository.confirmOfflineAssignment('tp-1', ownerUserId: 'u-1'),
          isFalse);
      expect(
        await repository.refuseOfflineAssignment('tp-1',
            ownerUserId: 'u-1', code: 'TAKEN', message: 'x'),
        isFalse,
      );
      await repository.recordAssignmentAttempt('tp-1', DateTime(2026, 12, 1, 11),
          ownerUserId: 'u-1');

      final row = (await reservations()).single;
      expect(row.ownerUserId, 'u-2');
      expect(row.status, OfflineAssignmentStatus.pending);
      expect(row.lastAttemptAt, isNull);
      expect(row.attemptCount, 2);
      expect((await db.select(db.participants).getSingle()).status, 'PENDENTE');
    });
  });

  group('overlayOfflineAssignment', () {
    const base = SessionParticipant(
      id: 'tp-1',
      sessionId: 'sess-1',
      name: 'Carlos',
      maskedCpf: '187.443.***-**',
      participationType: ParticipationType.teoricaEPratica,
      status: ParticipantStatus.necessitaReavaliacao,
      score: 55,
      assessmentStartTime: '2026-11-20T13:05:00.123Z',
    );

    final full = SessionParticipant(
      id: 'tp-1',
      sessionId: 'sess-1',
      name: 'Carlos',
      maskedCpf: '187.443.***-**',
      participationType: ParticipationType.teoricaEPratica,
      status: ParticipantStatus.necessitaReavaliacao,
      assignedConsultantId: 'c-antigo',
      assignedConsultantName: 'Antigo',
      score: 55,
      assessedByConsultantId: 'c-9',
      assessedAt: DateTime(2026, 11, 20, 13, 30),
      cnhCategory: 'AB',
      cnhExpiration: '2027-05-10',
      assessmentStartTime: '2026-11-20T13:05:00.123Z',
    );

    OfflineAssignment reservation({
      String owner = 'u-1',
      OfflineAssignmentStatus status = OfflineAssignmentStatus.pending,
    }) {
      return OfflineAssignment(
        participantId: 'tp-1',
        sessionId: 'sess-1',
        ownerUserId: owner,
        consultantId: 'c-1',
        consultantName: 'Carla Souza',
        participantName: 'Carlos',
        status: status,
        createdAt: DateTime(2026, 12, 1),
        attemptCount: 0,
      );
    }

    test('reserva pendente do usuário logado vira em avaliação, mantendo '
        'o resto', () {
      final shown = overlayOfflineAssignment(full, reservation(), 'u-1');

      expect(shown.status, ParticipantStatus.emAvaliacao);
      expect(shown.isWith('c-1'), isTrue);
      expect(shown.assignedConsultantId, 'c-1');
      expect(shown.assignedConsultantName, 'Carla Souza');
      expect(shown.offlinePending, isTrue);
      // Todo o resto é o do participante original.
      expect(shown.id, full.id);
      expect(shown.sessionId, full.sessionId);
      expect(shown.name, full.name);
      expect(shown.maskedCpf, full.maskedCpf);
      expect(shown.participationType, full.participationType);
      expect(shown.score, 55);
      expect(shown.assessedByConsultantId, 'c-9');
      expect(shown.assessedAt, DateTime(2026, 11, 20, 13, 30));
      expect(shown.cnhCategory, 'AB');
      expect(shown.cnhExpiration, '2027-05-10');
      expect(shown.assessmentStartTime, '2026-11-20T13:05:00.123Z');
    });

    test('sem reserva, de outro dono, recusada ou sem usuário: não muda nada',
        () {
      expect(overlayOfflineAssignment(base, null, 'u-1'), same(base));
      expect(overlayOfflineAssignment(base, reservation(owner: 'u-2'), 'u-1'),
          same(base));
      expect(
        overlayOfflineAssignment(base,
            reservation(status: OfflineAssignmentStatus.refused), 'u-1'),
        same(base),
      );
      expect(overlayOfflineAssignment(base, reservation(), null), same(base));
    });
  });

  group('fetchAssessment', () {
    const path = '/practical-assessments/by-participant/tp-1';

    void answer(Object? body) {
      when(() => api.get<Object?>(path)).thenAnswer(
        (_) async => Response<Object?>(
          requestOptions: RequestOptions(path: path),
          statusCode: 200,
          data: body,
        ),
      );
    }

    /// Como o `findByParticipant` do backend devolve: cada item com a nota, a
    /// infração e a categoria aninhadas.
    Map<String, dynamic> assessmentJson() => {
          'id': 'assess-1',
          'trainingParticipantId': 'tp-1',
          'consultantId': 'c-1',
          'date': '2026-09-30T00:00:00.000Z',
          'startTime': '2026-09-30T11:12:00.000Z',
          'endTime': '2026-09-30T11:31:00.000Z',
          'synced': true,
          'score': 86.7,
          'items': [
            {
              'id': 'item-1',
              'assessmentId': 'assess-1',
              'infractionNoteId': 'note-pm-1',
              'infractionNote': {
                'id': 'note-pm-1',
                'infractionId': 'inf-1',
                'noteType': 'PM',
                'comment': 'Ajuste feito somente após solicitação',
                'deduction': 3,
                'infraction': {
                  'id': 'inf-1',
                  'categoryId': 'cat-cv',
                  'description': 'Não ajustou o banco, cinto ou espelhos',
                  'order': 1,
                  'category': {
                    'id': 'cat-cv',
                    'code': 'CV',
                    'name': 'Controle do Veículo',
                    'description': null,
                    'order': 1,
                  },
                },
              },
            },
            // Um item sem a nota aninhada não tem o que mostrar: fica de fora.
            {'id': 'item-2', 'assessmentId': 'assess-1', 'infractionNoteId': 'x'},
          ],
        };

    test('traz a avaliação do backend, com cada item achatado', () async {
      answer(assessmentJson());

      final result = await repository.fetchAssessment('tp-1');

      final assessment = result.dataOrNull!;
      expect(assessment.score, 86.7);
      expect(assessment.startTime, DateTime.utc(2026, 9, 30, 11, 12));
      expect(assessment.endTime, DateTime.utc(2026, 9, 30, 11, 31));
      final item = assessment.items.single;
      expect(item.infractionNoteId, 'note-pm-1');
      expect(item.noteType, 'PM');
      expect(item.comment, 'Ajuste feito somente após solicitação');
      expect(item.deduction, 3);
      expect(item.infractionId, 'inf-1');
      expect(item.infractionDescription, 'Não ajustou o banco, cinto ou espelhos');
      expect(item.infractionOrder, 1);
      expect(item.categoryId, 'cat-cv');
      expect(item.categoryCode, 'CV');
      expect(item.categoryName, 'Controle do Veículo');
      expect(item.categoryOrder, 1);
    });

    test('sem avaliação no backend (200 sem corpo), sucesso vazio', () async {
      answer(null);

      final result = await repository.fetchAssessment('tp-1');

      expect(result.isSuccess, isTrue);
      expect(result.dataOrNull, isNull);
    });

    test('resposta fora do formato vira falha, com a mensagem genérica', () async {
      answer({'id': 'assess-1'});

      final result = await repository.fetchAssessment('tp-1');

      expect(
        result,
        isA<Failure<RemoteAssessment?>>().having(
            (f) => f.message, 'message', 'Não foi possível carregar o resultado.'),
      );
    });

    test('sem rede, a mensagem de falta de conexão', () async {
      when(() => api.get<Object?>(path)).thenThrow(
        const ApiException(message: 'Sem conexão', isNetworkError: true),
      );

      final result = await repository.fetchAssessment('tp-1');

      expect(
        result,
        isA<Failure<RemoteAssessment?>>()
            .having((f) => f.message, 'message', 'Sem conexão')
            .having((f) => f.exception, 'exception', isA<ApiException>()),
      );
    });
  });

  group('unassign', () {
    const unassignPath = '/practical-assessments/unassign';

    Future<void> seedMine({double? score}) async {
      await seedSession();
      await db.into(db.participants).insert(
            ParticipantsCompanion.insert(
              id: 'tp-1',
              sessionId: 'sess-1',
              name: 'Carlos Eduardo Nunes',
              cpf: '187.443.***-**',
              participationType: 'TEORICA_E_PRATICA',
              status: 'EM_AVALIACAO',
              assignedConsultantId: const Value('c-1'),
              assignedConsultantName: const Value('Carla Souza'),
              score: Value(score),
              cachedAt: DateTime(2026, 9, 22, 8),
            ),
          );
    }

    void answerOk() {
      when(() => api.post<Map<String, dynamic>>(unassignPath,
          data: any(named: 'data'))).thenAnswer(
        (_) async => Response<Map<String, dynamic>>(
          requestOptions: RequestOptions(path: unassignPath),
          statusCode: 201,
          data: {'unassigned': 1},
        ),
      );
    }

    test('libera no backend e já devolve a linha local a "Pendente"', () async {
      await seedMine();
      answerOk();

      final result = await repository.unassign('tp-1');

      expect(result.isSuccess, isTrue);
      final sent = verify(() => api.post<Map<String, dynamic>>(unassignPath,
          data: captureAny(named: 'data'))).captured.single;
      expect(sent, {
        'participantIds': ['tp-1'],
      });
      final row = await db.select(db.participants).getSingle();
      expect(row.status, ParticipantStatus.pendente.wireValue);
      expect(row.assignedConsultantId, isNull);
      expect(row.assignedConsultantName, isNull);
    });

    test('numa reavaliação, a linha volta ao status da nota anterior', () async {
      await seedMine(score: 62.5);
      answerOk();

      await repository.unassign('tp-1');

      final row = await db.select(db.participants).getSingle();
      expect(row.status, ParticipantStatus.necessitaReavaliacao.wireValue);
      expect(row.score, 62.5);
    });

    test('409 devolve o motivo e não mexe na linha local', () async {
      await seedMine();
      when(() => api.post<Map<String, dynamic>>(unassignPath,
          data: any(named: 'data'))).thenThrow(
        const ApiException(
          message: 'Um ou mais participantes não estão atribuídos a você',
          statusCode: 409,
        ),
      );

      final result = await repository.unassign('tp-1');

      expect(
        result,
        isA<Failure<void>>().having((f) => f.message, 'message',
            'Um ou mais participantes não estão atribuídos a você'),
      );
      final row = await db.select(db.participants).getSingle();
      expect(row.status, 'EM_AVALIACAO');
      expect(row.assignedConsultantId, 'c-1');
    });

    test('sem rede, a mensagem de falta de conexão', () async {
      await seedMine();
      when(() => api.post<Map<String, dynamic>>(unassignPath,
          data: any(named: 'data'))).thenThrow(
        const ApiException(message: 'Sem conexão', isNetworkError: true),
      );

      final result = await repository.unassign('tp-1');

      expect(
        result,
        isA<Failure<void>>().having((f) => f.message, 'message', 'Sem conexão'),
      );
    });

    test('erro inesperado do servidor vira uma mensagem genérica', () async {
      await seedMine();
      when(() => api.post<Map<String, dynamic>>(unassignPath,
          data: any(named: 'data'))).thenThrow(
        const ApiException(message: 'Internal server error', statusCode: 500),
      );

      final result = await repository.unassign('tp-1');

      expect(
        result,
        isA<Failure<void>>().having((f) => f.message, 'message',
            'Não foi possível desatribuir o participante. Tente de novo.'),
      );
    });
  });

  group('lookupCpf', () {
    const lookupPath = '/training-sessions/sess-1/participants/lookup';

    void lookupAnswers(Map<String, dynamic>? body) {
      when(() => api.post<Map<String, dynamic>>(lookupPath,
          data: any(named: 'data'))).thenAnswer(
        (_) async => Response<Map<String, dynamic>>(
          requestOptions: RequestOptions(path: lookupPath),
          statusCode: 200,
          data: body,
        ),
      );
    }

    test('manda o CPF no corpo e devolve o cadastro que o backend achou',
        () async {
      lookupAnswers({
        'registered': true,
        'name': 'Fernanda Lopes Meireles',
        'email': 'fernanda@empresa.com.br',
        'enrolled': false,
      });

      final result = await repository.lookupCpf('sess-1', '52998224725');

      final sent = verify(() => api.post<Map<String, dynamic>>(lookupPath,
          data: captureAny(named: 'data'))).captured.single;
      expect(sent, {'cpf': '52998224725'});
      final lookup = (result as Success<CpfLookup>).data;
      expect(lookup.registered, isTrue);
      expect(lookup.enrolled, isFalse);
      expect(lookup.name, 'Fernanda Lopes Meireles');
      expect(lookup.email, 'fernanda@empresa.com.br');
    });

    test('CPF já inscrito nesta sessão', () async {
      lookupAnswers({
        'registered': true,
        'name': 'Fernanda Lopes Meireles',
        'email': null,
        'enrolled': true,
      });

      final result = await repository.lookupCpf('sess-1', '52998224725');

      expect((result as Success<CpfLookup>).data.enrolled, isTrue);
    });

    test('resposta fora do formato vira falha, não "sem cadastro"', () async {
      lookupAnswers(null);

      final result = await repository.lookupCpf('sess-1', '52998224725');

      expect(
        result,
        isA<Failure<CpfLookup>>().having(
            (f) => f.message, 'message', 'Não foi possível consultar o CPF.'),
      );
    });

    test('sem rede ou com erro do servidor, a mesma falha de consulta',
        () async {
      when(() => api.post<Map<String, dynamic>>(lookupPath,
          data: any(named: 'data'))).thenThrow(
        const ApiException(message: 'Sem conexão', isNetworkError: true),
      );

      final result = await repository.lookupCpf('sess-1', '52998224725');

      expect(
        result,
        isA<Failure<CpfLookup>>().having(
            (f) => f.message, 'message', 'Não foi possível consultar o CPF.'),
      );
    });
  });

  group('add', () {
    const addPath = '/training-sessions/sess-1/participants';

    Map<String, dynamic> addedJson({
      String participationType = 'TEORICA_E_PRATICA',
    }) {
      return {
        'id': 'tp-9',
        'trainingSessionId': 'sess-1',
        'participantId': 'p-9',
        'participationType': participationType,
        'status': 'PENDENTE',
        'assignedConsultantId': null,
        'registeredAt': '2026-10-07T12:00:00.000Z',
        'participant': {
          'id': 'p-9',
          'name': 'Fernanda Lopes Meireles',
          'cpf': '52998224725',
          'email': 'fernanda@empresa.com.br',
        },
      };
    }

    void addAnswers(Map<String, dynamic>? body) {
      when(() => api.post<Map<String, dynamic>>(addPath,
          data: any(named: 'data'))).thenAnswer(
        (_) async => Response<Map<String, dynamic>>(
          requestOptions: RequestOptions(path: addPath),
          statusCode: 201,
          data: body,
        ),
      );
    }

    Object? sentBody() {
      return verify(() => api.post<Map<String, dynamic>>(addPath,
          data: captureAny(named: 'data'))).captured.single;
    }

    test(
        'inscreve no backend e a linha já entra no cache, com o CPF '
        'mascarado', () async {
      await seedSession();
      addAnswers(addedJson());

      final result = await repository.add(
        'sess-1',
        cpf: '52998224725',
        name: 'Fernanda Lopes Meireles',
        email: 'fernanda@empresa.com.br',
        participationType: ParticipationType.teoricaEPratica,
        cnhCategory: 'AB',
        cnhExpiration: '2027-03-12',
      );

      expect(sentBody(), {
        'cpf': '52998224725',
        'name': 'Fernanda Lopes Meireles',
        'email': 'fernanda@empresa.com.br',
        'participationType': 'TEORICA_E_PRATICA',
        'cnhCategory': 'AB',
        'cnhExpiration': '2027-03-12',
      });
      final added = (result as Success<SessionParticipant>).data;
      expect(added.id, 'tp-9');
      expect(added.name, 'Fernanda Lopes Meireles');
      expect(added.cnhCategory, 'AB');
      expect(added.cnhExpiration, '2027-03-12');

      final row = await db.select(db.participants).getSingle();
      expect(row.id, 'tp-9');
      expect(row.sessionId, 'sess-1');
      expect(row.name, 'Fernanda Lopes Meireles');
      expect(row.cpf, '529.982.***-**', reason: 'o CPF inteiro não é guardado');
      expect(row.status, 'PENDENTE');
      expect(row.participationType, 'TEORICA_E_PRATICA');
      expect(row.assignedConsultantId, isNull);
      expect(row.cnhCategory, 'AB');
      expect(row.cnhExpiration, '2027-03-12');
    });

    test('sem e-mail, o campo nem é enviado; somente teórica vai com o tipo',
        () async {
      await seedSession();
      addAnswers(addedJson(participationType: 'SOMENTE_TEORICA'));

      await repository.add(
        'sess-1',
        cpf: '52998224725',
        name: 'Fernanda Lopes Meireles',
        email: '',
        participationType: ParticipationType.somenteTeorica,
        cnhCategory: 'AB',
        cnhExpiration: '2027-03-12',
      );

      expect(sentBody(), {
        'cpf': '52998224725',
        'name': 'Fernanda Lopes Meireles',
        'participationType': 'SOMENTE_TEORICA',
        'cnhCategory': 'AB',
        'cnhExpiration': '2027-03-12',
      });
      final row = await db.select(db.participants).getSingle();
      expect(row.participationType, 'SOMENTE_TEORICA');
    });

    test('409 devolve o motivo e não cria linha', () async {
      await seedSession();
      when(() => api.post<Map<String, dynamic>>(addPath,
          data: any(named: 'data'))).thenThrow(
        const ApiException(
          message: 'CPF já inscrito neste treinamento',
          statusCode: 409,
        ),
      );

      final result = await repository.add(
        'sess-1',
        cpf: '52998224725',
        name: 'Fernanda Lopes Meireles',
        participationType: ParticipationType.teoricaEPratica,
        cnhCategory: 'AB',
        cnhExpiration: '2027-03-12',
      );

      expect(
        result,
        isA<Failure<SessionParticipant>>().having(
            (f) => f.message, 'message', 'CPF já inscrito neste treinamento'),
      );
      expect(await db.select(db.participants).get(), isEmpty);
    });

    test('400 (inscrições encerradas) devolve o motivo do backend', () async {
      await seedSession();
      when(() => api.post<Map<String, dynamic>>(addPath,
          data: any(named: 'data'))).thenThrow(
        const ApiException(
          message: 'Inscrições encerradas para este treinamento',
          statusCode: 400,
        ),
      );

      final result = await repository.add(
        'sess-1',
        cpf: '52998224725',
        name: 'Fernanda Lopes Meireles',
        participationType: ParticipationType.teoricaEPratica,
        cnhCategory: 'AB',
        cnhExpiration: '2027-03-12',
      );

      expect(
        result,
        isA<Failure<SessionParticipant>>().having((f) => f.message, 'message',
            'Inscrições encerradas para este treinamento'),
      );
    });

    test('erro inesperado do servidor vira uma mensagem genérica', () async {
      await seedSession();
      when(() => api.post<Map<String, dynamic>>(addPath,
          data: any(named: 'data'))).thenThrow(
        const ApiException(message: 'Internal server error', statusCode: 500),
      );

      final result = await repository.add(
        'sess-1',
        cpf: '52998224725',
        name: 'Fernanda Lopes Meireles',
        participationType: ParticipationType.teoricaEPratica,
        cnhCategory: 'AB',
        cnhExpiration: '2027-03-12',
      );

      expect(
        result,
        isA<Failure<SessionParticipant>>().having((f) => f.message, 'message',
            'Não foi possível adicionar o participante. Tente de novo.'),
      );
    });

    test('sem rede, a mensagem de falta de conexão', () async {
      await seedSession();
      when(() => api.post<Map<String, dynamic>>(addPath,
          data: any(named: 'data'))).thenThrow(
        const ApiException(message: 'Sem conexão', isNetworkError: true),
      );

      final result = await repository.add(
        'sess-1',
        cpf: '52998224725',
        name: 'Fernanda Lopes Meireles',
        participationType: ParticipationType.teoricaEPratica,
        cnhCategory: 'AB',
        cnhExpiration: '2027-03-12',
      );

      expect(
        result,
        isA<Failure<SessionParticipant>>()
            .having((f) => f.message, 'message', 'Sem conexão'),
      );
      expect(await db.select(db.participants).get(), isEmpty);
    });

    test('404 (sessão apagada) devolve a mensagem do servidor', () async {
      await seedSession();
      when(() => api.post<Map<String, dynamic>>(addPath,
          data: any(named: 'data'))).thenThrow(
        const ApiException(
          message: 'Treinamento não encontrado',
          statusCode: 404,
        ),
      );

      final result = await repository.add(
        'sess-1',
        cpf: '52998224725',
        name: 'Fernanda Lopes Meireles',
        participationType: ParticipationType.teoricaEPratica,
        cnhCategory: 'AB',
        cnhExpiration: '2027-03-12',
      );

      expect(
        result,
        isA<Failure<SessionParticipant>>().having(
            (f) => f.message, 'message', 'Treinamento não encontrado'),
      );
    });

    test(
        'aceito pelo backend com o corpo fora do formato: sucesso, sem linha '
        'no cache', () async {
      await seedSession();
      addAnswers(null);

      final result = await repository.add(
        'sess-1',
        cpf: '52998224725',
        name: 'Fernanda Lopes Meireles',
        participationType: ParticipationType.teoricaEPratica,
        cnhCategory: 'AB',
        cnhExpiration: '2027-03-12',
      );

      // Falhar aqui faria o admin tentar de novo e receber "CPF já inscrito".
      final added = (result as Success<SessionParticipant>).data;
      expect(added.name, 'Fernanda Lopes Meireles');
      expect(added.maskedCpf, '529.982.***-**');
      expect(added.cnhCategory, 'AB');
      expect(added.cnhExpiration, '2027-03-12');
      expect(await db.select(db.participants).get(), isEmpty);
    });

    test('sessão fora do cache: o backend inscreveu, e isso basta', () async {
      // Sem `seedSession()`: a linha local violaria a chave estrangeira.
      addAnswers(addedJson());

      final result = await repository.add(
        'sess-1',
        cpf: '52998224725',
        name: 'Fernanda Lopes Meireles',
        participationType: ParticipationType.teoricaEPratica,
        cnhCategory: 'AB',
        cnhExpiration: '2027-03-12',
      );

      expect(result.isSuccess, isTrue);
      expect(await db.select(db.participants).get(), isEmpty);
    });
  });

  group('updateData (edição de dados do participante, 01/12/2026)', () {
    const path = '/participants/tp-1';

    Future<void> seed() async {
      await seedSession();
      await db.into(db.participants).insert(
            ParticipantsCompanion.insert(
              id: 'tp-1',
              sessionId: 'sess-1',
              name: 'Ana',
              cpf: '042.118.***-**',
              participationType: 'TEORICA_E_PRATICA',
              status: 'PENDENTE',
              email: const Value('ana@x.com'),
              cnhCategory: const Value('B'),
              cnhExpiration: const Value('2026-01-10'),
              cachedAt: DateTime(2026, 9, 22, 8),
            ),
          );
    }

    void answer(Map<String, dynamic>? body) {
      when(() => api.patch<Map<String, dynamic>>(path, data: any(named: 'data')))
          .thenAnswer((_) async => Response<Map<String, dynamic>>(
                requestOptions: RequestOptions(path: path),
                statusCode: 200,
                data: body,
              ));
    }

    void failWith(Object error) {
      when(() => api.patch<Map<String, dynamic>>(path, data: any(named: 'data')))
          .thenThrow(error);
    }

    /// Por padrão muda os quatro; um campo `null` é "não mexe", e
    /// `(value: null)` é "limpa".
    Future<Result<bool>> update({
      String? name = 'Ana Paula',
      ({String? value})? email = const (value: 'nova@x.com'),
      ({String? value})? cnhCategory = const (value: 'AB'),
      ({String? value})? cnhExpiration = const (value: '2027-03-12'),
    }) {
      return repository.updateData(
        'tp-1',
        name: name,
        email: email,
        cnhCategory: cnhCategory,
        cnhExpiration: cnhExpiration,
      );
    }

    test('manda os quatro campos e só depois do 200 muda o cache', () async {
      await seed();
      answer({'id': 'tp-1', 'documentsCleared': true});

      final result = await update();

      expect(result.dataOrNull, isTrue);
      final sent = verify(() => api.patch<Map<String, dynamic>>(path,
          data: captureAny(named: 'data'))).captured.single;
      expect(sent, {
        'name': 'Ana Paula',
        'email': 'nova@x.com',
        'cnhCategory': 'AB',
        'cnhExpiration': '2027-03-12',
      });
      final row = await db.select(db.participants).getSingle();
      expect(row.name, 'Ana Paula');
      expect(row.email, 'nova@x.com');
      expect(row.cnhCategory, 'AB');
      expect(row.cnhExpiration, '2027-03-12');
    });

    test('e-mail e CNH vazios vão como null (limpam) e limpam o cache', () async {
      await seed();
      answer({'id': 'tp-1', 'documentsCleared': false});

      final result = await update(
        name: null,
        email: const (value: null),
        cnhCategory: const (value: null),
        cnhExpiration: const (value: null),
      );

      expect(result.dataOrNull, isFalse);
      final sent = verify(() => api.patch<Map<String, dynamic>>(path,
          data: captureAny(named: 'data'))).captured.single as Map;
      expect(sent.containsKey('name'), isFalse);
      expect(sent['email'], isNull);
      expect(sent.containsKey('email'), isTrue);
      expect(sent['cnhCategory'], isNull);
      expect(sent['cnhExpiration'], isNull);
      final row = await db.select(db.participants).getSingle();
      expect(row.email, isNull);
      expect(row.cnhCategory, isNull);
      expect(row.cnhExpiration, isNull);
    });

    test('manda só o que mudou, e só isso muda no cache (o resto pode estar velho)',
        () async {
      await seed();
      await (db.update(db.participants)..where((t) => t.id.equals('tp-1')))
          .write(const ParticipantsCompanion(email: Value(null)));
      answer({'id': 'tp-1', 'documentsCleared': false});

      await update(
        name: null,
        email: null,
        cnhCategory: null,
        cnhExpiration: const (value: '2027-03-12'),
      );

      final sent = verify(() => api.patch<Map<String, dynamic>>(path,
          data: captureAny(named: 'data'))).captured.single;
      expect(sent, {'cnhExpiration': '2027-03-12'});
      final row = await db.select(db.participants).getSingle();
      expect(row.cnhExpiration, '2027-03-12');
      expect(row.name, 'Ana', reason: 'não foi enviado, não muda');
      expect(row.cnhCategory, 'B');
      expect(row.email, isNull);
    });

    test('resposta sem documentsCleared vale false', () async {
      await seed();
      answer({'id': 'tp-1'});

      expect((await update()).dataOrNull, isFalse);
    });

    test('sem rede: Failure com a mensagem de conexão e cache intocado', () async {
      await seed();
      failWith(const ApiException(message: 'sem rede', isNetworkError: true));

      final result = await update();

      expect(result, isA<Failure<bool>>());
      expect((result as Failure<bool>).message, 'sem rede');
      final row = await db.select(db.participants).getSingle();
      expect(row.name, 'Ana');
      expect(row.cnhExpiration, '2026-01-10');
    });

    test('400 e 404: mostra a mensagem do servidor', () async {
      await seed();
      failWith(const ApiException(message: 'E-mail inválido', statusCode: 400));
      expect(((await update()) as Failure<bool>).message, 'E-mail inválido');

      failWith(const ApiException(message: 'Participante não encontrado', statusCode: 404));
      expect(((await update()) as Failure<bool>).message, 'Participante não encontrado');
    });

    test('403 (consultor fora do treinamento, ou treinamento que saiu de '
        'andamento): mostra a mensagem do servidor e baixa a sessão de novo',
        () async {
      await seed();
      when(() => api.get<Map<String, dynamic>>(any())).thenThrow(
          const ApiException(message: 'Sem conexão', isNetworkError: true));
      failWith(const ApiException(
        message: 'Este treinamento não está em andamento: o participante não '
            'pode mais ser editado.',
        statusCode: 403,
      ));

      final result = await update();

      expect((result as Failure<bool>).message,
          'Este treinamento não está em andamento: o participante não pode mais ser editado.');
      await pumpEventQueue();
      verify(() => api.get<Map<String, dynamic>>('/training-sessions/sess-1')).called(1);
      expect((await db.select(db.participants).getSingle()).name, 'Ana');
    });

    test('outro erro: mensagem genérica, cache intocado', () async {
      await seed();
      failWith(const ApiException(message: 'boom', statusCode: 500));

      final result = await update();

      expect((result as Failure<bool>).message,
          'Não foi possível salvar o participante. Tente de novo.');
      expect((await db.select(db.participants).getSingle()).name, 'Ana');
    });
  });

}
