import 'dart:convert';
import 'dart:io';

class ImportedCollection {
  final String id;
  final String name;
  final Directory directory;
  final int cardCount;
  final int imageCount;

  const ImportedCollection({
    required this.id,
    required this.name,
    required this.directory,
    required this.cardCount,
    required this.imageCount,
  });
}

class CollectionImportService {
  static const imageExtensions = {'.jpg', '.jpeg', '.png', '.webp', '.gif'};

  /// Imports one collection into the existing TCG Físico root.
  /// It never replaces an existing folder or card index entry.
  static Future<ImportedCollection> importDirectory({
    required Directory source,
    required Directory destinationRoot,
    required File sharedIndex,
  }) async {
    if (!await source.exists()) {
      throw const FormatException('A pasta selecionada não existe.');
    }

    final metadataFile = await _findMetadata(source);
    Map<String, dynamic>? decoded;
    if (metadataFile != null) {
      final value = jsonDecode(await metadataFile.readAsString());
      if (value is Map && value['cards'] is List) {
        decoded = Map<String, dynamic>.from(value);
      } else if (value is Map && value['set'] is Map && value['cards'] is List) {
        // Format emitted by the collection metadata crawler:
        // { set: { id, name, language }, totalCards, cards: [...] }.
        final set = Map<String, dynamic>.from(value['set'] as Map);
        decoded = <String, dynamic>{
          ...Map<String, dynamic>.from(value),
          'collectionId': set['id'],
          'collectionName': set['name'],
          'language': set['language'],
        };
      }
    }

    // Also support the crawler's usual layout: image-only collection folder
    // plus the app-wide /sdcard/meuapp/dados_cartas.json index.
    if (decoded == null && await sharedIndex.exists()) {
      final global = jsonDecode(await sharedIndex.readAsString());
      if (global is Map && global['cards'] is List) {
        final folder = _folderName(source);
        final prefix = folder.contains('_') ? folder.substring(0, folder.indexOf('_')) : '';
        final folderName = _normalizeName(folder.replaceFirst(RegExp(r'^\d+_'), ''));
        final matches = (global['cards'] as List).whereType<Map>().where((item) {
          final cardId = (item['collectionId'] ?? '').toString();
          final cardName = _normalizeName((item['collectionName'] ?? '').toString());
          return (prefix.isNotEmpty && cardId == prefix) ||
              (folderName.isNotEmpty && cardName == folderName);
        }).map((item) => Map<String, dynamic>.from(item)).toList();
        if (matches.isNotEmpty) {
          decoded = {
            'collectionId': matches.first['collectionId'],
            'collectionName': matches.first['collectionName'],
            'cards': matches,
          };
        }
      }
    }

    if (decoded == null || decoded['cards'] is! List) {
      throw const FormatException(
        'Não encontrei catálogo nesta pasta nem cartas correspondentes no índice /sdcard/meuapp/dados_cartas.json.',
      );
    }

    final cards = (decoded['cards'] as List)
        .whereType<Map>()
        .map((card) => Map<String, dynamic>.from(card))
        .toList();
    if (cards.isEmpty) {
      throw const FormatException('O catálogo não contém cartas válidas.');
    }

    final firstCard = cards.first;
    final id = (decoded['collectionId'] ?? decoded['id'] ?? firstCard['collectionId'] ?? '')
        .toString().trim();
    final name = (decoded['collectionName'] ?? decoded['name'] ??
            firstCard['collectionName'] ?? _folderName(source))
        .toString().trim();
    if (id.isEmpty || name.isEmpty) {
      throw const FormatException('Não foi possível identificar o ID e o nome da coleção.');
    }

    final normalizedCards = <Map<String, dynamic>>[];
    for (final card in cards) {
      final cardName = (card['name'] ?? '').toString().trim();
      final number = (card['number'] ?? card['numberSort'] ?? '').toString().trim();

      // Some scraped metadata incorrectly labels every record as Trainer /
      // Stadium. HP and evolutionary stage are reliable Pokemon indicators;
      // the first type is the card's primary type, while later entries are
      // attack-cost/other symbols and must not be used for type grouping.
      final stage = (card['stage'] ?? '').toString().toLowerCase().trim();
      final isPokemon = card['hp'] != null ||
          stage.startsWith('stage') ||
          (card['evolvesFrom'] ?? '').toString().trim().isNotEmpty;
      if (isPokemon) {
        card['supertype'] = 'Pokémon';
        card['category'] = 'Pokémon';
        final types = card['types'];
        if (types is List && types.isNotEmpty) {
          final primaryType = types.first.toString().trim();
          card['types'] = primaryType.isEmpty ? <String>[] : <String>[primaryType];
        }
        card['trainerSubtype'] = null;
      } else if ((card['supertype'] ?? '').toString().toLowerCase() == 'trainer') {
        // The source marks every Trainer as Stadium. Recover the subtype from
        // the card's own rules text when it explicitly identifies the category.
        final rules = (card['rulesText'] ?? '').toString().toLowerCase();
        if (rules.contains('supporter card during your turn')) {
          card['trainerSubtype'] = 'Supporter';
        } else if (rules.contains('stadium card during your turn')) {
          card['trainerSubtype'] = 'Stadium';
        } else if (rules.contains('pokemon tool') || rules.contains('pokémon tool')) {
          card['trainerSubtype'] = 'Pokémon Tool';
        } else {
          card['trainerSubtype'] = null;
          card['needsReview'] = true;
        }
      }

      final category = (card['supertype'] ?? card['category'] ?? '').toString().trim();
      if (cardName.isEmpty || number.isEmpty || category.isEmpty) {
        throw FormatException(
          'A carta "${cardName.isEmpty ? 'sem nome' : cardName}" está sem nome, numeração ou categoria. Nenhum arquivo foi copiado.',
        );
      }
      card['collectionId'] ??= id;
      card['collectionName'] ??= name;
      normalizedCards.add(card);
    }

    final imageCount = await _countImages(source);
    if (imageCount == 0) {
      throw const FormatException('Nenhuma imagem foi encontrada na pasta selecionada.');
    }

    // Validate that every indexed card image is actually present.
    final imageNames = <String>{};
    await for (final entity in source.list(recursive: true, followLinks: false)) {
      if (entity is File && _isImage(entity.path)) {
        imageNames.add(_normalizeFileName(entity.uri.pathSegments.last));
      }
    }
    final missing = normalizedCards.where((card) {
      final raw = (card['file'] ?? '').toString().replaceAll('\\', '/').split('/').last;
      final files = card['files'];
      final candidates = <String>[
        if (raw.isNotEmpty) raw,
        if (files is List) ...files.map((e) => e.toString().replaceAll('\\\\', '/').split('/').last),
        if ((card['slug'] ?? '').toString().isNotEmpty) (card['slug']).toString(),
      ];
      return candidates.isNotEmpty &&
          !candidates.any((candidate) => imageNames.contains(_normalizeFileName(candidate)) ||
              imageNames.any((image) => image.startsWith(_normalizeFileName(candidate) + '.') || image.startsWith(_normalizeFileName(candidate) + '__')));
    }).length;
    if (missing > 0) {
      throw FormatException('$missing carta(s) do catálogo não têm imagem correspondente. Nenhum arquivo foi copiado.');
    }

    await destinationRoot.create(recursive: true);
    final safeName = name
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(RegExp(r'\s+'), '_')
        .trim();
    // If the user selected a folder already inside the main TCG Físico
    // directory, register that exact folder in place. Do not create a second
    // ID_Name directory beside it.
    final sourcePath = source.absolute.path.replaceAll(RegExp(r'[/\\]+
    try {
      await _mergeSharedIndex(sharedIndex, normalizedCards);
    } catch (_) {
      // Roll back the copied folder if the app-wide index could not be updated.
      await target.delete(recursive: true);
      rethrow;
    }

    return ImportedCollection(
      id: id,
      name: name,
      directory: target,
      cardCount: normalizedCards.length,
      imageCount: imageCount,
    );
  }

  /// Reads metadata already placed inside a collection folder and merges
  /// its cards into the shared index. This supports users who manually copy
  /// a new collection directly into the TCG Físico root.
  static Future<void> registerExistingDirectoryMetadata({
    required Directory source,
    required File sharedIndex,
  }) async {
    final metadataFile = await _findMetadata(source);
    if (metadataFile == null) return;
    final value = jsonDecode(await metadataFile.readAsString());
    if (value is! Map || value['cards'] is! List) {
      throw const FormatException('O arquivo de metadados da coleção possui formato inválido.');
    }
    final set = value['set'] is Map
        ? Map<String, dynamic>.from(value['set'] as Map)
        : <String, dynamic>{};
    final rawCards = (value['cards'] as List)
        .whereType<Map>()
        .map((card) => Map<String, dynamic>.from(card))
        .toList();
    if (rawCards.isEmpty) return;
    final id = (value['collectionId'] ?? value['id'] ?? set['id'] ??
            rawCards.first['collectionId'] ?? '')
        .toString().trim();
    final name = (value['collectionName'] ?? value['name'] ?? set['name'] ??
            rawCards.first['collectionName'] ?? _folderName(source))
        .toString().trim();
    if (id.isEmpty || name.isEmpty) {
      throw const FormatException('Não foi possível identificar a coleção no metadado.');
    }

    final normalized = <Map<String, dynamic>>[];
    for (final card in rawCards) {
      final cardName = (card['name'] ?? '').toString().trim();
      final number = (card['number'] ?? card['numberSort'] ?? '').toString().trim();
      final stage = (card['stage'] ?? '').toString().toLowerCase().trim();
      final isPokemon = card['hp'] != null || stage.startsWith('stage') ||
          (card['evolvesFrom'] ?? '').toString().trim().isNotEmpty;
      if (isPokemon) {
        card['supertype'] = 'Pokémon';
        card['category'] = 'Pokémon';
        final types = card['types'];
        if (types is List && types.isNotEmpty) {
          final primaryType = types.first.toString().trim();
          card['types'] = primaryType.isEmpty ? <String>[] : <String>[primaryType];
        }
        card['trainerSubtype'] = null;
      } else if ((card['supertype'] ?? '').toString().toLowerCase() == 'trainer') {
        final rules = (card['rulesText'] ?? '').toString().toLowerCase();
        if (rules.contains('supporter card during your turn')) {
          card['trainerSubtype'] = 'Supporter';
        } else if (rules.contains('stadium card during your turn')) {
          card['trainerSubtype'] = 'Stadium';
        } else if (rules.contains('pokemon tool') || rules.contains('pokémon tool')) {
          card['trainerSubtype'] = 'Pokémon Tool';
        } else {
          card['trainerSubtype'] = null;
          card['needsReview'] = true;
        }
      }
      if (cardName.isEmpty || number.isEmpty) continue;
      card['collectionId'] ??= id;
      card['collectionName'] ??= name;
      normalized.add(card);
    }
    if (normalized.isNotEmpty) {
      await _mergeSharedIndex(sharedIndex, normalized, replaceExisting: true);
    }
  }

  /// Copies a user-selected set logo into /sdcard/meuapp/logos and
  /// registers it in the catalog consumed by the home screen.
  static Future<File> registerLogo({
    required File logoSource,
    required String collectionId,
    required Directory logosDirectory,
    required File logoCatalog,
  }) async {
    if (!await logoSource.exists() || !_isImage(logoSource.path)) {
      throw const FormatException('O arquivo selecionado não é uma imagem válida.');
    }
    await logosDirectory.create(recursive: true);
    final extension = logoSource.path.substring(logoSource.path.lastIndexOf('.')).toLowerCase();
    final filename = '${collectionId}_logo$extension';
    final destination = File('${logosDirectory.path}/$filename');
    await logoSource.copy(destination.path);

    final entries = <Map<String, dynamic>>[];
    if (await logoCatalog.exists()) {
      final decoded = jsonDecode(await logoCatalog.readAsString());
      if (decoded is! List) {
        throw const FormatException('O catálogo de logos existe, mas possui formato inválido.');
      }
      for (final entry in decoded) {
        if (entry is! Map) {
          throw const FormatException('O catálogo de logos contém uma entrada inválida.');
        }
        final item = Map<String, dynamic>.from(entry);
        if (item['id']?.toString() == collectionId) {
          item['arquivo'] = filename;
        }
        entries.add(item);
      }
    }
    if (!entries.any((entry) => entry['id']?.toString() == collectionId)) {
      entries.add({'id': collectionId, 'arquivo': filename});
    }

    final temp = File('${logoCatalog.path}.tmp');
    try {
      await temp.writeAsString(const JsonEncoder.withIndent('  ').convert(entries), flush: true);
      await temp.rename(logoCatalog.path);
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      rethrow;
    }
    return destination;
  }

  static Future<File?> _findMetadata(Directory source) async {
    for (final filename in ['collection.json', 'dados_cartas.json']) {
      final file = File('${source.path}/$filename');
      if (await file.exists()) return file;
    }
    // Also accept metadata_<collection>_<id>.json files without renaming.
    await for (final entity in source.list(followLinks: false)) {
      if (entity is File) {
        final filename = entity.uri.pathSegments.last.toLowerCase();
        if (filename.startsWith('metadata_') && filename.endsWith('.json')) {
          return entity;
        }
      }
    }
    return null;
  }

  static Future<void> _mergeSharedIndex(
    File sharedIndex,
    List<Map<String, dynamic>> newCards, {
    bool replaceExisting = false,
  }) async {
    // Keep every top-level field from the existing catalog. Some app builds
    // store collection metadata, schema information and ordering alongside cards.
    final payload = <String, dynamic>{};
    final existing = <Map<String, dynamic>>[];
    if (await sharedIndex.exists()) {
      final decoded = jsonDecode(await sharedIndex.readAsString());
      if (decoded is! Map || decoded['cards'] is! List) {
        throw const FormatException(
          'O índice global existe, mas não possui o formato esperado. O arquivo original foi preservado.',
        );
      }
      payload.addAll(Map<String, dynamic>.from(decoded));
      for (final item in decoded['cards'] as List) {
        if (item is! Map) {
          throw const FormatException(
            'O índice global contém uma entrada de carta inválida. O arquivo original foi preservado.',
          );
        }
        existing.add(Map<String, dynamic>.from(item));
      }
    }

    final positions = <String, int>{};
    for (var i = 0; i < existing.length; i++) {
      positions[_cardKey(existing[i])] = i;
    }
    for (final card in newCards) {
      final key = _cardKey(card);
      final position = positions[key];
      if (position == null) {
        positions[key] = existing.length;
        existing.add(Map<String, dynamic>.from(card));
      } else if (replaceExisting) {
        // Refresh generated fields while retaining any extra app-specific
        // fields that may already be attached to this card record.
        existing[position] = <String, dynamic>{...existing[position], ...card};
      }
    }

    payload['version'] ??= 1;
    payload['generatedAt'] = DateTime.now().toIso8601String();
    payload['cards'] = existing;

    await sharedIndex.parent.create(recursive: true);
    final temp = File('${sharedIndex.path}.tmp');
    try {
      await temp.writeAsString(
        const JsonEncoder.withIndent('  ').convert(payload),
        flush: true,
      );
      // On Android/Linux rename within the same directory replaces atomically;
      // never delete the only valid copy before the new index is ready.
      await temp.rename(sharedIndex.path);
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      rethrow;
    }
  }

  static String _cardKey(Map<String, dynamic> card) =>
      '${card['collectionId']}|${card['slug'] ?? card['file'] ?? card['number']}';

  static Future<int> _countImages(Directory source) async {
    var count = 0;
    await for (final entity in source.list(recursive: true, followLinks: false)) {
      if (entity is File && _isImage(entity.path)) count++;
    }
    return count;
  }

  static bool _isImage(String path) {
    final lower = path.toLowerCase();
    return imageExtensions.any(lower.endsWith);
  }

  static String _normalizeName(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();

  static String _normalizeFileName(String value) {
    final lower = value.toLowerCase();
    final dot = lower.lastIndexOf('.');
    return dot > 0 ? lower.substring(0, dot) : lower;
  }

  static String _folderName(Directory directory) {
    final path = directory.path.replaceAll(RegExp(r'[/\\]+$'), '');
    return path.split(Platform.pathSeparator).last;
  }

  static Future<void> _copyDirectory(Directory source, Directory target) async {
    await target.create(recursive: true);
    await for (final entity in source.list(recursive: false, followLinks: false)) {
      final name = entity.uri.pathSegments
          .where((segment) => segment.isNotEmpty)
          .last;
      final newPath = '${target.path}/$name';
      if (entity is Directory) {
        await _copyDirectory(entity, Directory(newPath));
      } else if (entity is File) {
        await File(newPath).parent.create(recursive: true);
        await entity.copy(newPath);
      }
    }
  }
}
), '');
    final rootPath = destinationRoot.absolute.path.replaceAll(RegExp(r'[/\\]+
    try {
      await _mergeSharedIndex(sharedIndex, normalizedCards);
    } catch (_) {
      // Roll back the copied folder if the app-wide index could not be updated.
      await target.delete(recursive: true);
      rethrow;
    }

    return ImportedCollection(
      id: id,
      name: name,
      directory: target,
      cardCount: normalizedCards.length,
      imageCount: imageCount,
    );
  }

  /// Reads metadata already placed inside a collection folder and merges
  /// its cards into the shared index. This supports users who manually copy
  /// a new collection directly into the TCG Físico root.
  static Future<void> registerExistingDirectoryMetadata({
    required Directory source,
    required File sharedIndex,
  }) async {
    final metadataFile = await _findMetadata(source);
    if (metadataFile == null) return;
    final value = jsonDecode(await metadataFile.readAsString());
    if (value is! Map || value['cards'] is! List) {
      throw const FormatException('O arquivo de metadados da coleção possui formato inválido.');
    }
    final set = value['set'] is Map
        ? Map<String, dynamic>.from(value['set'] as Map)
        : <String, dynamic>{};
    final rawCards = (value['cards'] as List)
        .whereType<Map>()
        .map((card) => Map<String, dynamic>.from(card))
        .toList();
    if (rawCards.isEmpty) return;
    final id = (value['collectionId'] ?? value['id'] ?? set['id'] ??
            rawCards.first['collectionId'] ?? '')
        .toString().trim();
    final name = (value['collectionName'] ?? value['name'] ?? set['name'] ??
            rawCards.first['collectionName'] ?? _folderName(source))
        .toString().trim();
    if (id.isEmpty || name.isEmpty) {
      throw const FormatException('Não foi possível identificar a coleção no metadado.');
    }

    final normalized = <Map<String, dynamic>>[];
    for (final card in rawCards) {
      final cardName = (card['name'] ?? '').toString().trim();
      final number = (card['number'] ?? card['numberSort'] ?? '').toString().trim();
      final stage = (card['stage'] ?? '').toString().toLowerCase().trim();
      final isPokemon = card['hp'] != null || stage.startsWith('stage') ||
          (card['evolvesFrom'] ?? '').toString().trim().isNotEmpty;
      if (isPokemon) {
        card['supertype'] = 'Pokémon';
        card['category'] = 'Pokémon';
        final types = card['types'];
        if (types is List && types.isNotEmpty) {
          final primaryType = types.first.toString().trim();
          card['types'] = primaryType.isEmpty ? <String>[] : <String>[primaryType];
        }
        card['trainerSubtype'] = null;
      } else if ((card['supertype'] ?? '').toString().toLowerCase() == 'trainer') {
        final rules = (card['rulesText'] ?? '').toString().toLowerCase();
        if (rules.contains('supporter card during your turn')) {
          card['trainerSubtype'] = 'Supporter';
        } else if (rules.contains('stadium card during your turn')) {
          card['trainerSubtype'] = 'Stadium';
        } else if (rules.contains('pokemon tool') || rules.contains('pokémon tool')) {
          card['trainerSubtype'] = 'Pokémon Tool';
        } else {
          card['trainerSubtype'] = null;
          card['needsReview'] = true;
        }
      }
      if (cardName.isEmpty || number.isEmpty) continue;
      card['collectionId'] ??= id;
      card['collectionName'] ??= name;
      normalized.add(card);
    }
    if (normalized.isNotEmpty) {
      await _mergeSharedIndex(sharedIndex, normalized, replaceExisting: true);
    }
  }

  /// Copies a user-selected set logo into /sdcard/meuapp/logos and
  /// registers it in the catalog consumed by the home screen.
  static Future<File> registerLogo({
    required File logoSource,
    required String collectionId,
    required Directory logosDirectory,
    required File logoCatalog,
  }) async {
    if (!await logoSource.exists() || !_isImage(logoSource.path)) {
      throw const FormatException('O arquivo selecionado não é uma imagem válida.');
    }
    await logosDirectory.create(recursive: true);
    final extension = logoSource.path.substring(logoSource.path.lastIndexOf('.')).toLowerCase();
    final filename = '${collectionId}_logo$extension';
    final destination = File('${logosDirectory.path}/$filename');
    await logoSource.copy(destination.path);

    final entries = <Map<String, dynamic>>[];
    if (await logoCatalog.exists()) {
      final decoded = jsonDecode(await logoCatalog.readAsString());
      if (decoded is! List) {
        throw const FormatException('O catálogo de logos existe, mas possui formato inválido.');
      }
      for (final entry in decoded) {
        if (entry is! Map) {
          throw const FormatException('O catálogo de logos contém uma entrada inválida.');
        }
        final item = Map<String, dynamic>.from(entry);
        if (item['id']?.toString() == collectionId) {
          item['arquivo'] = filename;
        }
        entries.add(item);
      }
    }
    if (!entries.any((entry) => entry['id']?.toString() == collectionId)) {
      entries.add({'id': collectionId, 'arquivo': filename});
    }

    final temp = File('${logoCatalog.path}.tmp');
    try {
      await temp.writeAsString(const JsonEncoder.withIndent('  ').convert(entries), flush: true);
      await temp.rename(logoCatalog.path);
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      rethrow;
    }
    return destination;
  }

  static Future<File?> _findMetadata(Directory source) async {
    for (final filename in ['collection.json', 'dados_cartas.json']) {
      final file = File('${source.path}/$filename');
      if (await file.exists()) return file;
    }
    // Also accept metadata_<collection>_<id>.json files without renaming.
    await for (final entity in source.list(followLinks: false)) {
      if (entity is File) {
        final filename = entity.uri.pathSegments.last.toLowerCase();
        if (filename.startsWith('metadata_') && filename.endsWith('.json')) {
          return entity;
        }
      }
    }
    return null;
  }

  static Future<void> _mergeSharedIndex(
    File sharedIndex,
    List<Map<String, dynamic>> newCards, {
    bool replaceExisting = false,
  }) async {
    // Keep every top-level field from the existing catalog. Some app builds
    // store collection metadata, schema information and ordering alongside cards.
    final payload = <String, dynamic>{};
    final existing = <Map<String, dynamic>>[];
    if (await sharedIndex.exists()) {
      final decoded = jsonDecode(await sharedIndex.readAsString());
      if (decoded is! Map || decoded['cards'] is! List) {
        throw const FormatException(
          'O índice global existe, mas não possui o formato esperado. O arquivo original foi preservado.',
        );
      }
      payload.addAll(Map<String, dynamic>.from(decoded));
      for (final item in decoded['cards'] as List) {
        if (item is! Map) {
          throw const FormatException(
            'O índice global contém uma entrada de carta inválida. O arquivo original foi preservado.',
          );
        }
        existing.add(Map<String, dynamic>.from(item));
      }
    }

    final positions = <String, int>{};
    for (var i = 0; i < existing.length; i++) {
      positions[_cardKey(existing[i])] = i;
    }
    for (final card in newCards) {
      final key = _cardKey(card);
      final position = positions[key];
      if (position == null) {
        positions[key] = existing.length;
        existing.add(Map<String, dynamic>.from(card));
      } else if (replaceExisting) {
        // Refresh generated fields while retaining any extra app-specific
        // fields that may already be attached to this card record.
        existing[position] = <String, dynamic>{...existing[position], ...card};
      }
    }

    payload['version'] ??= 1;
    payload['generatedAt'] = DateTime.now().toIso8601String();
    payload['cards'] = existing;

    await sharedIndex.parent.create(recursive: true);
    final temp = File('${sharedIndex.path}.tmp');
    try {
      await temp.writeAsString(
        const JsonEncoder.withIndent('  ').convert(payload),
        flush: true,
      );
      // On Android/Linux rename within the same directory replaces atomically;
      // never delete the only valid copy before the new index is ready.
      await temp.rename(sharedIndex.path);
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      rethrow;
    }
  }

  static String _cardKey(Map<String, dynamic> card) =>
      '${card['collectionId']}|${card['slug'] ?? card['file'] ?? card['number']}';

  static Future<int> _countImages(Directory source) async {
    var count = 0;
    await for (final entity in source.list(recursive: true, followLinks: false)) {
      if (entity is File && _isImage(entity.path)) count++;
    }
    return count;
  }

  static bool _isImage(String path) {
    final lower = path.toLowerCase();
    return imageExtensions.any(lower.endsWith);
  }

  static String _normalizeName(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();

  static String _normalizeFileName(String value) {
    final lower = value.toLowerCase();
    final dot = lower.lastIndexOf('.');
    return dot > 0 ? lower.substring(0, dot) : lower;
  }

  static String _folderName(Directory directory) {
    final path = directory.path.replaceAll(RegExp(r'[/\\]+$'), '');
    return path.split(Platform.pathSeparator).last;
  }

  static Future<void> _copyDirectory(Directory source, Directory target) async {
    await target.create(recursive: true);
    await for (final entity in source.list(recursive: false, followLinks: false)) {
      final name = entity.uri.pathSegments
          .where((segment) => segment.isNotEmpty)
          .last;
      final newPath = '${target.path}/$name';
      if (entity is Directory) {
        await _copyDirectory(entity, Directory(newPath));
      } else if (entity is File) {
        await File(newPath).parent.create(recursive: true);
        await entity.copy(newPath);
      }
    }
  }
}
), '');
    final sourceAlreadyInRoot = Directory(sourcePath).parent.absolute.path
        .replaceAll(RegExp(r'[/\\]+
    try {
      await _mergeSharedIndex(sharedIndex, normalizedCards);
    } catch (_) {
      // Roll back the copied folder if the app-wide index could not be updated.
      await target.delete(recursive: true);
      rethrow;
    }

    return ImportedCollection(
      id: id,
      name: name,
      directory: target,
      cardCount: normalizedCards.length,
      imageCount: imageCount,
    );
  }

  /// Reads metadata already placed inside a collection folder and merges
  /// its cards into the shared index. This supports users who manually copy
  /// a new collection directly into the TCG Físico root.
  static Future<void> registerExistingDirectoryMetadata({
    required Directory source,
    required File sharedIndex,
  }) async {
    final metadataFile = await _findMetadata(source);
    if (metadataFile == null) return;
    final value = jsonDecode(await metadataFile.readAsString());
    if (value is! Map || value['cards'] is! List) {
      throw const FormatException('O arquivo de metadados da coleção possui formato inválido.');
    }
    final set = value['set'] is Map
        ? Map<String, dynamic>.from(value['set'] as Map)
        : <String, dynamic>{};
    final rawCards = (value['cards'] as List)
        .whereType<Map>()
        .map((card) => Map<String, dynamic>.from(card))
        .toList();
    if (rawCards.isEmpty) return;
    final id = (value['collectionId'] ?? value['id'] ?? set['id'] ??
            rawCards.first['collectionId'] ?? '')
        .toString().trim();
    final name = (value['collectionName'] ?? value['name'] ?? set['name'] ??
            rawCards.first['collectionName'] ?? _folderName(source))
        .toString().trim();
    if (id.isEmpty || name.isEmpty) {
      throw const FormatException('Não foi possível identificar a coleção no metadado.');
    }

    final normalized = <Map<String, dynamic>>[];
    for (final card in rawCards) {
      final cardName = (card['name'] ?? '').toString().trim();
      final number = (card['number'] ?? card['numberSort'] ?? '').toString().trim();
      final stage = (card['stage'] ?? '').toString().toLowerCase().trim();
      final isPokemon = card['hp'] != null || stage.startsWith('stage') ||
          (card['evolvesFrom'] ?? '').toString().trim().isNotEmpty;
      if (isPokemon) {
        card['supertype'] = 'Pokémon';
        card['category'] = 'Pokémon';
        final types = card['types'];
        if (types is List && types.isNotEmpty) {
          final primaryType = types.first.toString().trim();
          card['types'] = primaryType.isEmpty ? <String>[] : <String>[primaryType];
        }
        card['trainerSubtype'] = null;
      } else if ((card['supertype'] ?? '').toString().toLowerCase() == 'trainer') {
        final rules = (card['rulesText'] ?? '').toString().toLowerCase();
        if (rules.contains('supporter card during your turn')) {
          card['trainerSubtype'] = 'Supporter';
        } else if (rules.contains('stadium card during your turn')) {
          card['trainerSubtype'] = 'Stadium';
        } else if (rules.contains('pokemon tool') || rules.contains('pokémon tool')) {
          card['trainerSubtype'] = 'Pokémon Tool';
        } else {
          card['trainerSubtype'] = null;
          card['needsReview'] = true;
        }
      }
      if (cardName.isEmpty || number.isEmpty) continue;
      card['collectionId'] ??= id;
      card['collectionName'] ??= name;
      normalized.add(card);
    }
    if (normalized.isNotEmpty) {
      await _mergeSharedIndex(sharedIndex, normalized, replaceExisting: true);
    }
  }

  /// Copies a user-selected set logo into /sdcard/meuapp/logos and
  /// registers it in the catalog consumed by the home screen.
  static Future<File> registerLogo({
    required File logoSource,
    required String collectionId,
    required Directory logosDirectory,
    required File logoCatalog,
  }) async {
    if (!await logoSource.exists() || !_isImage(logoSource.path)) {
      throw const FormatException('O arquivo selecionado não é uma imagem válida.');
    }
    await logosDirectory.create(recursive: true);
    final extension = logoSource.path.substring(logoSource.path.lastIndexOf('.')).toLowerCase();
    final filename = '${collectionId}_logo$extension';
    final destination = File('${logosDirectory.path}/$filename');
    await logoSource.copy(destination.path);

    final entries = <Map<String, dynamic>>[];
    if (await logoCatalog.exists()) {
      final decoded = jsonDecode(await logoCatalog.readAsString());
      if (decoded is! List) {
        throw const FormatException('O catálogo de logos existe, mas possui formato inválido.');
      }
      for (final entry in decoded) {
        if (entry is! Map) {
          throw const FormatException('O catálogo de logos contém uma entrada inválida.');
        }
        final item = Map<String, dynamic>.from(entry);
        if (item['id']?.toString() == collectionId) {
          item['arquivo'] = filename;
        }
        entries.add(item);
      }
    }
    if (!entries.any((entry) => entry['id']?.toString() == collectionId)) {
      entries.add({'id': collectionId, 'arquivo': filename});
    }

    final temp = File('${logoCatalog.path}.tmp');
    try {
      await temp.writeAsString(const JsonEncoder.withIndent('  ').convert(entries), flush: true);
      await temp.rename(logoCatalog.path);
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      rethrow;
    }
    return destination;
  }

  static Future<File?> _findMetadata(Directory source) async {
    for (final filename in ['collection.json', 'dados_cartas.json']) {
      final file = File('${source.path}/$filename');
      if (await file.exists()) return file;
    }
    // Also accept metadata_<collection>_<id>.json files without renaming.
    await for (final entity in source.list(followLinks: false)) {
      if (entity is File) {
        final filename = entity.uri.pathSegments.last.toLowerCase();
        if (filename.startsWith('metadata_') && filename.endsWith('.json')) {
          return entity;
        }
      }
    }
    return null;
  }

  static Future<void> _mergeSharedIndex(
    File sharedIndex,
    List<Map<String, dynamic>> newCards, {
    bool replaceExisting = false,
  }) async {
    // Keep every top-level field from the existing catalog. Some app builds
    // store collection metadata, schema information and ordering alongside cards.
    final payload = <String, dynamic>{};
    final existing = <Map<String, dynamic>>[];
    if (await sharedIndex.exists()) {
      final decoded = jsonDecode(await sharedIndex.readAsString());
      if (decoded is! Map || decoded['cards'] is! List) {
        throw const FormatException(
          'O índice global existe, mas não possui o formato esperado. O arquivo original foi preservado.',
        );
      }
      payload.addAll(Map<String, dynamic>.from(decoded));
      for (final item in decoded['cards'] as List) {
        if (item is! Map) {
          throw const FormatException(
            'O índice global contém uma entrada de carta inválida. O arquivo original foi preservado.',
          );
        }
        existing.add(Map<String, dynamic>.from(item));
      }
    }

    final positions = <String, int>{};
    for (var i = 0; i < existing.length; i++) {
      positions[_cardKey(existing[i])] = i;
    }
    for (final card in newCards) {
      final key = _cardKey(card);
      final position = positions[key];
      if (position == null) {
        positions[key] = existing.length;
        existing.add(Map<String, dynamic>.from(card));
      } else if (replaceExisting) {
        // Refresh generated fields while retaining any extra app-specific
        // fields that may already be attached to this card record.
        existing[position] = <String, dynamic>{...existing[position], ...card};
      }
    }

    payload['version'] ??= 1;
    payload['generatedAt'] = DateTime.now().toIso8601String();
    payload['cards'] = existing;

    await sharedIndex.parent.create(recursive: true);
    final temp = File('${sharedIndex.path}.tmp');
    try {
      await temp.writeAsString(
        const JsonEncoder.withIndent('  ').convert(payload),
        flush: true,
      );
      // On Android/Linux rename within the same directory replaces atomically;
      // never delete the only valid copy before the new index is ready.
      await temp.rename(sharedIndex.path);
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      rethrow;
    }
  }

  static String _cardKey(Map<String, dynamic> card) =>
      '${card['collectionId']}|${card['slug'] ?? card['file'] ?? card['number']}';

  static Future<int> _countImages(Directory source) async {
    var count = 0;
    await for (final entity in source.list(recursive: true, followLinks: false)) {
      if (entity is File && _isImage(entity.path)) count++;
    }
    return count;
  }

  static bool _isImage(String path) {
    final lower = path.toLowerCase();
    return imageExtensions.any(lower.endsWith);
  }

  static String _normalizeName(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();

  static String _normalizeFileName(String value) {
    final lower = value.toLowerCase();
    final dot = lower.lastIndexOf('.');
    return dot > 0 ? lower.substring(0, dot) : lower;
  }

  static String _folderName(Directory directory) {
    final path = directory.path.replaceAll(RegExp(r'[/\\]+$'), '');
    return path.split(Platform.pathSeparator).last;
  }

  static Future<void> _copyDirectory(Directory source, Directory target) async {
    await target.create(recursive: true);
    await for (final entity in source.list(recursive: false, followLinks: false)) {
      final name = entity.uri.pathSegments
          .where((segment) => segment.isNotEmpty)
          .last;
      final newPath = '${target.path}/$name';
      if (entity is Directory) {
        await _copyDirectory(entity, Directory(newPath));
      } else if (entity is File) {
        await File(newPath).parent.create(recursive: true);
        await entity.copy(newPath);
      }
    }
  }
}
), '') == rootPath;
    final canonicalTarget = Directory('${destinationRoot.path}/${id}_${safeName}');
    final target = sourceAlreadyInRoot ? source : canonicalTarget;
    final sourceIsTarget = sourceAlreadyInRoot ||
        (await canonicalTarget.exists() &&
            await FileSystemEntity.identical(source.path, canonicalTarget.path));
    if (await canonicalTarget.exists() && !sourceIsTarget) {
      throw FormatException('A coleção "$name" (ID $id) já existe. Nada foi substituído.');
    }

    if (!sourceIsTarget) await _copyDirectory(source, target);
    try {
      await _mergeSharedIndex(sharedIndex, normalizedCards);
    } catch (_) {
      // Roll back the copied folder if the app-wide index could not be updated.
      await target.delete(recursive: true);
      rethrow;
    }

    return ImportedCollection(
      id: id,
      name: name,
      directory: target,
      cardCount: normalizedCards.length,
      imageCount: imageCount,
    );
  }

  /// Reads metadata already placed inside a collection folder and merges
  /// its cards into the shared index. This supports users who manually copy
  /// a new collection directly into the TCG Físico root.
  static Future<void> registerExistingDirectoryMetadata({
    required Directory source,
    required File sharedIndex,
  }) async {
    final metadataFile = await _findMetadata(source);
    if (metadataFile == null) return;
    final value = jsonDecode(await metadataFile.readAsString());
    if (value is! Map || value['cards'] is! List) {
      throw const FormatException('O arquivo de metadados da coleção possui formato inválido.');
    }
    final set = value['set'] is Map
        ? Map<String, dynamic>.from(value['set'] as Map)
        : <String, dynamic>{};
    final rawCards = (value['cards'] as List)
        .whereType<Map>()
        .map((card) => Map<String, dynamic>.from(card))
        .toList();
    if (rawCards.isEmpty) return;
    final id = (value['collectionId'] ?? value['id'] ?? set['id'] ??
            rawCards.first['collectionId'] ?? '')
        .toString().trim();
    final name = (value['collectionName'] ?? value['name'] ?? set['name'] ??
            rawCards.first['collectionName'] ?? _folderName(source))
        .toString().trim();
    if (id.isEmpty || name.isEmpty) {
      throw const FormatException('Não foi possível identificar a coleção no metadado.');
    }

    final normalized = <Map<String, dynamic>>[];
    for (final card in rawCards) {
      final cardName = (card['name'] ?? '').toString().trim();
      final number = (card['number'] ?? card['numberSort'] ?? '').toString().trim();
      final stage = (card['stage'] ?? '').toString().toLowerCase().trim();
      final isPokemon = card['hp'] != null || stage.startsWith('stage') ||
          (card['evolvesFrom'] ?? '').toString().trim().isNotEmpty;
      if (isPokemon) {
        card['supertype'] = 'Pokémon';
        card['category'] = 'Pokémon';
        final types = card['types'];
        if (types is List && types.isNotEmpty) {
          final primaryType = types.first.toString().trim();
          card['types'] = primaryType.isEmpty ? <String>[] : <String>[primaryType];
        }
        card['trainerSubtype'] = null;
      } else if ((card['supertype'] ?? '').toString().toLowerCase() == 'trainer') {
        final rules = (card['rulesText'] ?? '').toString().toLowerCase();
        if (rules.contains('supporter card during your turn')) {
          card['trainerSubtype'] = 'Supporter';
        } else if (rules.contains('stadium card during your turn')) {
          card['trainerSubtype'] = 'Stadium';
        } else if (rules.contains('pokemon tool') || rules.contains('pokémon tool')) {
          card['trainerSubtype'] = 'Pokémon Tool';
        } else {
          card['trainerSubtype'] = null;
          card['needsReview'] = true;
        }
      }
      if (cardName.isEmpty || number.isEmpty) continue;
      card['collectionId'] ??= id;
      card['collectionName'] ??= name;
      normalized.add(card);
    }
    if (normalized.isNotEmpty) {
      await _mergeSharedIndex(sharedIndex, normalized, replaceExisting: true);
    }
  }

  /// Copies a user-selected set logo into /sdcard/meuapp/logos and
  /// registers it in the catalog consumed by the home screen.
  static Future<File> registerLogo({
    required File logoSource,
    required String collectionId,
    required Directory logosDirectory,
    required File logoCatalog,
  }) async {
    if (!await logoSource.exists() || !_isImage(logoSource.path)) {
      throw const FormatException('O arquivo selecionado não é uma imagem válida.');
    }
    await logosDirectory.create(recursive: true);
    final extension = logoSource.path.substring(logoSource.path.lastIndexOf('.')).toLowerCase();
    final filename = '${collectionId}_logo$extension';
    final destination = File('${logosDirectory.path}/$filename');
    await logoSource.copy(destination.path);

    final entries = <Map<String, dynamic>>[];
    if (await logoCatalog.exists()) {
      final decoded = jsonDecode(await logoCatalog.readAsString());
      if (decoded is! List) {
        throw const FormatException('O catálogo de logos existe, mas possui formato inválido.');
      }
      for (final entry in decoded) {
        if (entry is! Map) {
          throw const FormatException('O catálogo de logos contém uma entrada inválida.');
        }
        final item = Map<String, dynamic>.from(entry);
        if (item['id']?.toString() == collectionId) {
          item['arquivo'] = filename;
        }
        entries.add(item);
      }
    }
    if (!entries.any((entry) => entry['id']?.toString() == collectionId)) {
      entries.add({'id': collectionId, 'arquivo': filename});
    }

    final temp = File('${logoCatalog.path}.tmp');
    try {
      await temp.writeAsString(const JsonEncoder.withIndent('  ').convert(entries), flush: true);
      await temp.rename(logoCatalog.path);
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      rethrow;
    }
    return destination;
  }

  static Future<File?> _findMetadata(Directory source) async {
    for (final filename in ['collection.json', 'dados_cartas.json']) {
      final file = File('${source.path}/$filename');
      if (await file.exists()) return file;
    }
    // Also accept metadata_<collection>_<id>.json files without renaming.
    await for (final entity in source.list(followLinks: false)) {
      if (entity is File) {
        final filename = entity.uri.pathSegments.last.toLowerCase();
        if (filename.startsWith('metadata_') && filename.endsWith('.json')) {
          return entity;
        }
      }
    }
    return null;
  }

  static Future<void> _mergeSharedIndex(
    File sharedIndex,
    List<Map<String, dynamic>> newCards, {
    bool replaceExisting = false,
  }) async {
    // Keep every top-level field from the existing catalog. Some app builds
    // store collection metadata, schema information and ordering alongside cards.
    final payload = <String, dynamic>{};
    final existing = <Map<String, dynamic>>[];
    if (await sharedIndex.exists()) {
      final decoded = jsonDecode(await sharedIndex.readAsString());
      if (decoded is! Map || decoded['cards'] is! List) {
        throw const FormatException(
          'O índice global existe, mas não possui o formato esperado. O arquivo original foi preservado.',
        );
      }
      payload.addAll(Map<String, dynamic>.from(decoded));
      for (final item in decoded['cards'] as List) {
        if (item is! Map) {
          throw const FormatException(
            'O índice global contém uma entrada de carta inválida. O arquivo original foi preservado.',
          );
        }
        existing.add(Map<String, dynamic>.from(item));
      }
    }

    final positions = <String, int>{};
    for (var i = 0; i < existing.length; i++) {
      positions[_cardKey(existing[i])] = i;
    }
    for (final card in newCards) {
      final key = _cardKey(card);
      final position = positions[key];
      if (position == null) {
        positions[key] = existing.length;
        existing.add(Map<String, dynamic>.from(card));
      } else if (replaceExisting) {
        // Refresh generated fields while retaining any extra app-specific
        // fields that may already be attached to this card record.
        existing[position] = <String, dynamic>{...existing[position], ...card};
      }
    }

    payload['version'] ??= 1;
    payload['generatedAt'] = DateTime.now().toIso8601String();
    payload['cards'] = existing;

    await sharedIndex.parent.create(recursive: true);
    final temp = File('${sharedIndex.path}.tmp');
    try {
      await temp.writeAsString(
        const JsonEncoder.withIndent('  ').convert(payload),
        flush: true,
      );
      // On Android/Linux rename within the same directory replaces atomically;
      // never delete the only valid copy before the new index is ready.
      await temp.rename(sharedIndex.path);
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      rethrow;
    }
  }

  static String _cardKey(Map<String, dynamic> card) =>
      '${card['collectionId']}|${card['slug'] ?? card['file'] ?? card['number']}';

  static Future<int> _countImages(Directory source) async {
    var count = 0;
    await for (final entity in source.list(recursive: true, followLinks: false)) {
      if (entity is File && _isImage(entity.path)) count++;
    }
    return count;
  }

  static bool _isImage(String path) {
    final lower = path.toLowerCase();
    return imageExtensions.any(lower.endsWith);
  }

  static String _normalizeName(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();

  static String _normalizeFileName(String value) {
    final lower = value.toLowerCase();
    final dot = lower.lastIndexOf('.');
    return dot > 0 ? lower.substring(0, dot) : lower;
  }

  static String _folderName(Directory directory) {
    final path = directory.path.replaceAll(RegExp(r'[/\\]+$'), '');
    return path.split(Platform.pathSeparator).last;
  }

  static Future<void> _copyDirectory(Directory source, Directory target) async {
    await target.create(recursive: true);
    await for (final entity in source.list(recursive: false, followLinks: false)) {
      final name = entity.uri.pathSegments
          .where((segment) => segment.isNotEmpty)
          .last;
      final newPath = '${target.path}/$name';
      if (entity is Directory) {
        await _copyDirectory(entity, Directory(newPath));
      } else if (entity is File) {
        await File(newPath).parent.create(recursive: true);
        await entity.copy(newPath);
      }
    }
  }
}
