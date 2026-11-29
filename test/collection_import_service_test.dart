import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pokemon_tcg_app/services/collection_import_service.dart';

void main() {
  group('CollectionImportService', () {
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('tcg_collection_test_');
    });

    tearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    test('imports a valid collection and preserves nested card images', () async {
      final source = Directory('${temp.path}/incoming');
      await source.create();
      final cardsDir = Directory('${source.path}/cartas');
      await cardsDir.create();
      await File('${cardsDir.path}/pikachu.png').writeAsBytes([1, 2, 3]);
      await File('${source.path}/logo.png').writeAsBytes([4, 5, 6]);
      await File('${source.path}/collection.json').writeAsString(jsonEncode({
        'collectionId': '999',
        'collectionName': 'Teste Nova Coleção',
        'cards': [
          {'name': 'Pikachu', 'number': '001/010', 'supertype': 'Pokémon', 'types': ['Lightning'], 'file': 'pikachu.png'}
        ]
      }));

      final result = await CollectionImportService.importDirectory(
        source: source,
        destinationRoot: Directory('${temp.path}/meuapp/colecoes'),
      );

      expect(result.id, '999');
      expect(result.name, 'Teste Nova Coleção');
      expect(result.cardCount, 1);
      expect(result.imageCount, 2);
      expect(await File('${result.directory.path}/cartas/pikachu.png').exists(), isTrue);
      expect(await File('${result.directory.path}/logo.png').exists(), isTrue);
    });

    test('rejects collections without a catalog', () async {
      final source = Directory('${temp.path}/empty');
      await source.create();
      await File('${source.path}/card.png').writeAsBytes([1]);
      expect(
        () => CollectionImportService.importDirectory(
          source: source,
          destinationRoot: Directory('${temp.path}/target'),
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
      final destination = Directory('${temp.path}/target');
      await CollectionImportService.importDirectory(source: source, destinationRoot: destination);
      await expectLater(
        CollectionImportService.importDirectory(source: source, destinationRoot: destination),
        throwsFormatException,
      );
    });
  });
}
