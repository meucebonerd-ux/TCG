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

  static Future<ImportedCollection> importDirectory({
    required Directory source,
    required Directory destinationRoot,
  }) async {
    if (!await source.exists()) {
      throw const FormatException('A pasta selecionada não existe.');
    }

    final metadataFile = await _findMetadata(source);
    if (metadataFile == null) {
      throw const FormatException(
        'Catálogo não encontrado. A pasta precisa conter collection.json ou dados_cartas.json.',
      );
    }

    final decoded = jsonDecode(await metadataFile.readAsString());
    if (decoded is! Map || decoded['cards'] is! List) {
      throw const FormatException('O catálogo precisa conter uma lista "cards".');
    }

    final rawCards = decoded['cards'] as List;
    final cards = rawCards.whereType<Map>().toList();
    if (cards.isEmpty) {
      throw const FormatException('O catálogo não contém cartas válidas.');
    }

    final firstCard = cards.first;
    final id = (decoded['collectionId'] ??
            decoded['id'] ??
            firstCard['collectionId'] ??
            '')
        .toString()
        .trim();
    final name = (decoded['collectionName'] ??
            decoded['name'] ??
            firstCard['collectionName'] ??
            _folderName(source))
        .toString()
        .trim();

    if (id.isEmpty || name.isEmpty) {
      throw const FormatException(
        'Não foi possível identificar o ID e o nome da coleção no catálogo.',
      );
    }

    final invalidCards = cards.where((card) {
      final cardName = (card['name'] ?? '').toString().trim();
      final number = (card['number'] ?? card['numberSort'] ?? '').toString().trim();
      final supertype = (card['supertype'] ?? card['category'] ?? '').toString().trim();
      return cardName.isEmpty || number.isEmpty || supertype.isEmpty;
    }).length;
    if (invalidCards > 0) {
      throw FormatException(
        'O catálogo tem $invalidCards carta(s) sem nome, numeração ou categoria/tipo. Corrija o catálogo antes de importar.',
      );
    }

    var imageCount = 0;
    await for (final entity in source.list(recursive: true, followLinks: false)) {
      if (entity is File && _isImage(entity.path)) imageCount++;
    }
    if (imageCount == 0) {
      throw const FormatException('Nenhuma imagem de carta foi encontrada na pasta.');
    }

    await destinationRoot.create(recursive: true);
    final safeName = name
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(RegExp(r'\\s+'), '_')
        .trim();
    final target = Directory('${destinationRoot.path}/${id}_${safeName}');
    if (await target.exists()) {
      throw FormatException(
        'A coleção "$name" (ID $id) já existe em ${target.path}. Nada foi substituído.',
      );
    }

    await _copyDirectory(source, target);
    return ImportedCollection(
      id: id,
      name: name,
      directory: target,
      cardCount: cards.length,
      imageCount: imageCount,
    );
  }

  static Future<File?> _findMetadata(Directory source) async {
    for (final filename in ['collection.json', 'dados_cartas.json']) {
      final file = File('${source.path}/$filename');
      if (await file.exists()) return file;
    }
    return null;
  }

  static bool _isImage(String path) {
    final lower = path.toLowerCase();
    return imageExtensions.any(lower.endsWith);
  }

  static String _folderName(Directory directory) {
    final path = directory.path.replaceAll(RegExp(r'[/\\]+$'), '');
    return path.split(Platform.pathSeparator).last;
  }

  static Future<void> _copyDirectory(Directory source, Directory target) async {
    await target.create(recursive: true);
    await for (final entity in source.list(recursive: false, followLinks: false)) {
      final name = entity.uri.pathSegments.isNotEmpty
          ? entity.uri.pathSegments.last
          : entity.path.split(Platform.pathSeparator).last;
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
