import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pokemon_tcg_app/services/collection_import_service.dart';

void main() {
  group('CollectionImportService', () {
    late Directory temp;
    late Directory collectionRoot;
    late File sharedIndex;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('tcg_collection_test_');
      collectionRoot = Directory('${temp.path}/meuapp/tcg físico');
      sharedIndex = File('${temp.path}/meuapp/dados_cartas.json');
    });

    tearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    test('reuses an existing unaccented TCG Fisico root instead of creating a second folder', () async {
      final appRoot = Directory('${temp.path}/meuapp');
      final existing = Directory('${appRoot.path}/tcg fisico');
      await existing.create(recursive: true);

      final resolved = await CollectionImportService.resolveCollectionRoot(appRoot: appRoot);

      expect(resolved.path, existing.path);
      expect(await Directory('${appRoot.path}/tcg físico').exists(), isFalse);
    });

    test('imports a valid collection into the existing TCG Fisico root', () async {
      final source = Directory('${temp.path}/incoming');
      final cardsDir = Directory('${source.path}/cartas');
      await cardsDir.create(recursive: true);
      await File('${cardsDir.path}/pikachu.png').writeAsBytes([1, 2, 3]);
      await File('${source.path}/logo.png').writeAsBytes([4, 5, 6]);
      await File('${source.path}/collection.json').writeAsString(jsonEncode({
        'collectionId': '999',
        'collectionName': 'Teste Nova Coleção',
        'cards': [
          {'name': 'Pikachu', 'number': '001/010', 'supertype': 'Pokémon', 'types': ['Lightning'], 'file': 'pikachu.png', 'slug': 'pikachu'}
        ]
      }));

      final result = await CollectionImportService.importDirectory(
        source: source,
        destinationRoot: collectionRoot,
        sharedIndex: sharedIndex,
      );

      expect(result.id, '999');
      expect(result.name, 'Teste Nova Coleção');
      expect(result.cardCount, 1);
      expect(result.imageCount, 2);
      expect(result.directory.path, '${collectionRoot.path}/999_Teste_Nova_Coleção');
      expect(await File('${result.directory.path}/cartas/pikachu.png').exists(), isTrue);
      expect(await File('${result.directory.path}/logo.png').exists(), isTrue);
      final index = jsonDecode(await sharedIndex.readAsString()) as Map;
      expect((index['cards'] as List).length, 1);
    });

    test('imports crawler image-only folders using the shared card index', () async {
      final source = Directory('${temp.path}/999_Nova_Colecao');
      await source.create(recursive: true);
      await File('${source.path}/pikachu.png').writeAsBytes([1, 2, 3]);
      await sharedIndex.parent.create(recursive: true);
      await sharedIndex.writeAsString(jsonEncode({
        'version': 1,
        'cards': [
          {
            'collectionId': '999',
            'collectionName': 'Nova Coleção',
            'name': 'Pikachu',
            'number': '001/010',
            'supertype': 'Pokemon',
            'types': ['Lightning'],
            'file': 'pikachu',
            'slug': 'pikachu'
          }
        ]
      }));

      final result = await CollectionImportService.importDirectory(
        source: source,
        destinationRoot: collectionRoot,
        sharedIndex: sharedIndex,
      );

      expect(result.id, '999');
      expect(result.name, 'Nova Coleção');
      expect(result.cardCount, 1);
      expect(await File('${result.directory.path}/pikachu.png').exists(), isTrue);
    });


    test('preserves all existing top-level catalog metadata when merging', () async {
      final source = Directory('${temp.path}/incoming');
      await source.create(recursive: true);
      await File('${source.path}/pikachu.png').writeAsBytes([1, 2, 3]);
      await File('${source.path}/collection.json').writeAsString(jsonEncode({
        'collectionId': '999',
        'collectionName': 'Nova',
        'cards': [
          {'name': 'Pikachu', 'number': '1/1', 'supertype': 'Pokémon', 'file': 'pikachu.png', 'slug': 'pikachu'}
        ]
      }));
      await sharedIndex.parent.create(recursive: true);
      await sharedIndex.writeAsString(jsonEncode({
        'version': 7,
        'schemaVersion': 3,
        'collections': [{'id': 'old', 'name': 'Coleção antiga'}],
        'generatedAt': '2026-01-01T00:00:00.000Z',
        'cards': [
          {'collectionId': 'old', 'slug': 'old-card', 'name': 'Carta antiga'}
        ]
      }));

      await CollectionImportService.importDirectory(
        source: source,
        destinationRoot: collectionRoot,
        sharedIndex: sharedIndex,
      );

      final index = jsonDecode(await sharedIndex.readAsString()) as Map;
      expect(index['version'], 7);
      expect(index['schemaVersion'], 3);
      expect(index['collections'], [{'id': 'old', 'name': 'Coleção antiga'}]);
      expect((index['cards'] as List).length, 2);
    });

    test('does not destroy an invalid existing global index', () async {
      final source = Directory('${temp.path}/incoming');
      await source.create(recursive: true);
      await File('${source.path}/pikachu.png').writeAsBytes([1, 2, 3]);
      await File('${source.path}/collection.json').writeAsString(jsonEncode({
        'collectionId': '999',
        'collectionName': 'Nova',
        'cards': [
          {'name': 'Pikachu', 'number': '1/1', 'supertype': 'Pokémon', 'file': 'pikachu.png', 'slug': 'pikachu'}
        ]
      }));
      await sharedIndex.parent.create(recursive: true);
      const original = '{ arquivo inválido';
      await sharedIndex.writeAsString(original);

      await expectLater(
        CollectionImportService.importDirectory(
          source: source,
          destinationRoot: collectionRoot,
          sharedIndex: sharedIndex,
        ),
        throwsFormatException,
      );

      expect(await sharedIndex.readAsString(), original);
      expect(await Directory('${collectionRoot.path}/999_Nova').exists(), isFalse);
    });

    test('rejects collections without a catalog', () async {
      final source = Directory('${temp.path}/empty');
      await source.create();
      await File('${source.path}/card.png').writeAsBytes([1]);
      expect(
        () => CollectionImportService.importDirectory(
          source: source,
          destinationRoot: collectionRoot,
          sharedIndex: sharedIndex,
        ),
        throwsFormatException,
      );
    });

    test('imports metadata_<name>_<id>.json and repairs scraped Pokemon categories', () async {
      final source = Directory('${temp.path}/incoming');
      await source.create(recursive: true);
      await File('${source.path}/bellsprout.webp').writeAsBytes([1, 2, 3]);
      await File('${source.path}/fight-arena.webp').writeAsBytes([4, 5, 6]);
      await File('${source.path}/metadata_Aura_Seeker_111254.json').writeAsString(jsonEncode({
        'generatedAt': '2026-11-29T16:49:21.614Z',
        'set': {'id': '111254', 'name': 'Aura Seeker', 'language': 'JP'},
        'totalCards': 2,
        'cards': [
          {
            'collectionId': '111254', 'collectionName': 'Aura Seeker',
            'name': 'Bellsprout', 'number': '001/078', 'numberSort': 1,
            'file': 'bellsprout.webp', 'slug': 'bellsprout-aura-seeker-001-078',
            'hp': 60, 'stage': 'Basic', 'supertype': 'Trainer',
            'trainerSubtype': 'Stadium', 'types': ['Grass', 'Fire', 'Colorless']
          },
          {
            'collectionId': '111254', 'collectionName': 'Aura Seeker',
            'name': 'Fight Arena', 'number': '078/078', 'numberSort': 78,
            'file': 'fight-arena.webp', 'slug': 'fight-arena-aura-seeker-078-078',
            'stage': 'BASIC', 'supertype': 'Trainer', 'trainerSubtype': 'Stadium',
            'rulesText': 'You may play only 1 Stadium card during your turn.'
          }
        ]
      }));

      final result = await CollectionImportService.importDirectory(
        source: source,
        destinationRoot: collectionRoot,
        sharedIndex: sharedIndex,
      );

      expect(result.id, '111254');
      expect(result.name, 'Aura Seeker');
      final index = jsonDecode(await sharedIndex.readAsString()) as Map;
      final cards = index['cards'] as List;
      final pokemon = cards.firstWhere((card) => card['name'] == 'Bellsprout');
      final trainer = cards.firstWhere((card) => card['name'] == 'Fight Arena');
      expect(pokemon['supertype'], 'Pokémon');
      expect(pokemon['types'], ['Grass']);
      expect(pokemon['trainerSubtype'], isNull);
      expect(trainer['supertype'], 'Trainer');
      expect(trainer['trainerSubtype'], 'Stadium');
      expect(trainer['needsReview'], isNot(true));
      expect(await File('${result.directory.path}/metadata_Aura_Seeker_111254.json').exists(), isTrue);
    });

    test('imports a selected folder in TCG Fisico in place without creating a duplicate', () async {
      final source = Directory('${collectionRoot.path}/Aura_Seeker');
      await source.create(recursive: true);
      await File('${source.path}/bellsprout.webp').writeAsBytes([1, 2, 3]);
      await File('${source.path}/metadata_Aura_Seeker_111254.json').writeAsString(jsonEncode({
        'set': {'id': '111254', 'name': 'Aura Seeker', 'language': 'JP'},
        'cards': [
          {
            'name': 'Bellsprout', 'number': '001/078',
            'file': 'bellsprout.webp', 'slug': 'bellsprout-aura-seeker-001-078',
            'hp': 60, 'stage': 'Basic', 'supertype': 'Trainer', 'types': ['Grass']
          }
        ]
      }));

      final result = await CollectionImportService.importDirectory(
        source: source,
        destinationRoot: collectionRoot,
        sharedIndex: sharedIndex,
      );

      expect(result.directory.absolute.path, source.absolute.path);
      expect(await Directory('${collectionRoot.path}/111254_Aura_Seeker').exists(), isFalse);
      expect(await File('${source.path}/bellsprout.webp').exists(), isTrue);
      expect((jsonDecode(await sharedIndex.readAsString()) as Map)['cards'], hasLength(1));
    });

    test('synchronizes metadata from a folder already placed in TCG Fisico', () async {
      final source = Directory('${collectionRoot.path}/111254_Aura_Seeker');
      await source.create(recursive: true);
      await File('${source.path}/bellsprout.webp').writeAsBytes([1, 2, 3]);
      await File('${source.path}/metadata_Aura_Seeker_111254.json').writeAsString(jsonEncode({
        'set': {'id': '111254', 'name': 'Aura Seeker', 'language': 'JP'},
        'totalCards': 1,
        'cards': [
          {
            'collectionId': '111254', 'collectionName': 'Aura Seeker',
            'name': 'Bellsprout', 'number': '001/078', 'numberSort': 1,
            'file': 'bellsprout.webp', 'slug': 'bellsprout-aura-seeker-001-078',
            'hp': 60, 'stage': 'Basic', 'supertype': 'Trainer',
            'trainerSubtype': 'Stadium', 'types': ['Grass', 'Fire', 'Colorless']
          }
        ]
      }));

      await sharedIndex.parent.create(recursive: true);
      await sharedIndex.writeAsString(jsonEncode({
        'schemaVersion': 3,
        'cards': [
          {
            'collectionId': '111254',
            'slug': 'bellsprout-aura-seeker-001-078',
            'name': 'Bellsprout',
            'supertype': 'Trainer',
            'trainerSubtype': 'Stadium',
            'appCustomField': 'preservar'
          }
        ]
      }));

      await CollectionImportService.registerExistingDirectoryMetadata(
        source: source,
        sharedIndex: sharedIndex,
      );

      final index = jsonDecode(await sharedIndex.readAsString()) as Map;
      final cards = index['cards'] as List;
      expect(cards.length, 1);
      expect(cards.first['collectionId'], '111254');
      expect(cards.first['supertype'], 'Pokémon');
      expect(cards.first['types'], ['Grass']);
      expect(cards.first['appCustomField'], 'preservar');
      expect(index['schemaVersion'], 3);
    });

    test('registers a selected collection logo without removing existing entries', () async {
      final logoSource = File('${temp.path}/aura-seeker-logo.webp');
      await logoSource.writeAsBytes([1, 2, 3]);
      final logos = Directory('${temp.path}/meuapp/logos');
      final catalog = File('${logos.path}/catalogo.json');
      await logos.create(recursive: true);
      await catalog.writeAsString(jsonEncode([
        {'id': 'old', 'arquivo': 'old.png', 'ano': 2025}
      ]));

      final registered = await CollectionImportService.registerLogo(
        logoSource: logoSource,
        collectionId: '111254',
        logosDirectory: logos,
        logoCatalog: catalog,
      );

      expect(await registered.exists(), isTrue);
      expect(registered.uri.pathSegments.last, '111254_logo.webp');
      final entries = jsonDecode(await catalog.readAsString()) as List;
      expect(entries.length, 2);
      expect(entries.first['ano'], 2025);
      expect(entries.last['id'], '111254');
      expect(entries.last['arquivo'], '111254_logo.webp');
    });

    test('does not overwrite an already imported collection', () async {
      final source = Directory('${temp.path}/incoming');
      await source.create();
      await File('${source.path}/card.png').writeAsBytes([1]);
      await File('${source.path}/collection.json').writeAsString(jsonEncode({
        'collectionId': '999',
        'collectionName': 'Nova',
        'cards': [{'name': 'Pikachu', 'number': '1/1', 'supertype': 'Pokémon'}]
      }));
      await CollectionImportService.importDirectory(
        source: source,
        destinationRoot: collectionRoot,
        sharedIndex: sharedIndex,
      );
      await expectLater(
        CollectionImportService.importDirectory(
          source: source,
          destinationRoot: collectionRoot,
          sharedIndex: sharedIndex,
        ),
        throwsFormatException,
      );
    });
  });
}
