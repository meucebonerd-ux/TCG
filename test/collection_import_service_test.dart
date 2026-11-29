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
