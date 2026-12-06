import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

/// Completa somente os metadados ausentes das cartas japonesas.
/// Não baixa imagens e grava os resultados no próprio cartas.json.
class JapanMetadataSync {
  static const int _workers = 3;
  static const int _saveEvery = 4;

  static const Map<String, String> _headers = {
    'User-Agent':
        'Mozilla/5.0 (Linux; Android 16) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36',
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    'Accept-Language': 'en-US,en;q=0.9',
    'Referer': 'https://www.tcgcollector.com/',
  };

  static Future<Map<String, int>> syncCollection({
    required File cardsFile,
    required String collectionId,
  }) async {
    final decoded = jsonDecode(await cardsFile.readAsString());
    if (decoded is! Map || decoded['cards'] is! List) {
      throw const FormatException('cartas.json japonês possui formato inválido.');
    }

    final payload = Map<String, dynamic>.from(decoded);
    final cards = (payload['cards'] as List)
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();

    final now = DateTime.now().toUtc();
    final tasks = <int>[];
    for (var i = 0; i < cards.length; i++) {
      final card = cards[i];
      final status = (card['metadataStatus'] ?? '').toString();
      final fetchedAt = DateTime.tryParse(
        (card['metadataFetchedAt'] ?? '').toString(),
      );
      final recentlyPartial = status == 'partial' &&
          fetchedAt != null &&
          now.difference(fetchedAt.toUtc()) < const Duration(days: 3);
      final hasClassification =
          (card['supertype'] ?? '').toString().trim().isNotEmpty &&
          (card['supertype'] ?? '').toString().toLowerCase() != 'unknown';
      if (status == 'complete' || (hasClassification && status.isEmpty) ||
          recentlyPartial) {
        continue;
      }
      final url = (card['url'] ?? '').toString().trim();
      if (url.isEmpty) continue;
      final uri = Uri.tryParse(url);
      if (uri == null ||
          uri.host != 'www.tcgcollector.com' ||
          !uri.path.startsWith('/cards/')) {
        continue;
      }
      tasks.add(i);
    }

    if (tasks.isEmpty) {
      return {'updated': 0, 'pending': 0, 'failed': 0};
    }

    var cursor = 0;
    var completed = 0;
    var updated = 0;
    var failed = 0;
    Future<void> writeQueue = Future<void>.value();

    Future<void> persist() {
      writeQueue = writeQueue.then((_) async {
        payload['cards'] = cards;
        final temp = File('${cardsFile.path}.metadata.tmp');
        await temp.writeAsString(
          const JsonEncoder.withIndent('  ').convert(payload),
          flush: true,
        );
        if (await cardsFile.exists()) await cardsFile.delete();
        await temp.rename(cardsFile.path);
      });
      return writeQueue;
    }

    // Uma única consulta inicial evita disparar dezenas de timeouts quando
    // o aparelho está offline. Se o site bloquear HTTP direto, usa o Reader.
    final firstCard = cards[tasks.first];
    var readerMode = false;
    Map<String, dynamic> firstFields = {};
    try {
      final target = Uri.parse(firstCard['url'].toString());
      try {
        final direct = await http
            .get(target, headers: _headers)
            .timeout(const Duration(seconds: 8));
        if (direct.statusCode == 200) {
          firstFields = _extractMetadata(direct.body);
        }
      } catch (_) {}
      if (firstFields.isEmpty || firstFields['supertype'] == null) {
        final reader = await http
            .get(
              Uri.parse('https://r.jina.ai/${target.toString()}'),
              headers: const {'Accept': 'text/plain', 'X-Engine': 'browser'},
            )
            .timeout(const Duration(seconds: 12));
        if (reader.statusCode != 200) {
          return {'updated': 0, 'pending': cards.length, 'failed': tasks.length};
        }
        firstFields = _extractMetadata(reader.body);
        readerMode = true;
      }
      if (firstFields.isEmpty || firstFields['supertype'] == null) {
        return {'updated': 0, 'pending': cards.length, 'failed': tasks.length};
      }
      firstCard.addAll(firstFields);
      firstCard['collectionId'] = collectionId;
      firstCard['metadataSource'] = 'TCG Collector';
      firstCard['metadataFetchedAt'] = DateTime.now().toUtc().toIso8601String();
      final firstSupertype = (firstFields['supertype'] ?? '').toString();
      final firstTypes = firstFields['types'];
      final firstClassified = firstSupertype == 'Pokemon'
          ? firstTypes is List && firstTypes.isNotEmpty
          : firstSupertype == 'Trainer'
              ? (firstFields['trainerSubtype'] ?? '').toString().isNotEmpty
              : firstSupertype == 'Energy'
                  ? (firstFields['energyCategory'] ?? '').toString().isNotEmpty
                  : false;
      firstCard['metadataStatus'] = firstClassified ? 'complete' : 'partial';
      updated++;
      completed++;
      await persist();
    } catch (_) {
      return {'updated': 0, 'pending': cards.length, 'failed': tasks.length};
    }

    final remainingTasks = tasks.skip(1).toList();
    Future<void> worker() async {
      while (true) {
        final taskPosition = cursor++;
        if (taskPosition >= remainingTasks.length) return;
        final cardIndex = remainingTasks[taskPosition];
        final card = cards[cardIndex];
        try {
          final uri = Uri.parse(card['url'].toString());
          final response = readerMode
              ? await http
                  .get(
                    Uri.parse('https://r.jina.ai/${uri.toString()}'),
                    headers: const {'Accept': 'text/plain', 'X-Engine': 'browser'},
                  )
                  .timeout(const Duration(seconds: 25))
              : await http
                  .get(uri, headers: _headers)
                  .timeout(const Duration(seconds: 22));
          if (response.statusCode != 200) {
            throw HttpException('TCG Collector respondeu HTTP ${response.statusCode}');
          }

          final fields = _extractMetadata(response.body);
          if (fields.isEmpty) {
            throw const FormatException(
              'A página foi recebida, mas os campos da carta não foram reconhecidos.',
            );
          }

          card.addAll(fields);
          card['collectionId'] = collectionId;
          card['metadataSource'] = 'TCG Collector';
          card['metadataFetchedAt'] = DateTime.now().toUtc().toIso8601String();
          final supertype = (fields['supertype'] ?? '').toString();
          final types = fields['types'];
          final classified = supertype == 'Pokemon'
              ? types is List && types.isNotEmpty
              : supertype == 'Trainer'
                  ? (fields['trainerSubtype'] ?? '').toString().isNotEmpty
                  : supertype == 'Energy'
                      ? (fields['energyCategory'] ?? '').toString().isNotEmpty
                      : false;
          card['metadataStatus'] = classified ? 'complete' : 'partial';
          updated++;
        } catch (_) {
          failed++;
        } finally {
          completed++;
          if (completed % _saveEvery == 0) {
            await persist();
          }
          if (readerMode) {
            await Future<void>.delayed(const Duration(seconds: 3));
          }
        }
      }
    }

    final workerCount = readerMode ? 1 : _workers;
    await Future.wait(
      List.generate(
        workerCount < remainingTasks.length ? workerCount : remainingTasks.length,
        (_) => worker(),
      ),
    );
    await persist();

    final pending = cards.where((card) {
      final status = (card['metadataStatus'] ?? '').toString();
      return status != 'complete';
    }).length;
    return {'updated': updated, 'pending': pending, 'failed': failed};
  }

  static Map<String, dynamic> _extractMetadata(String source) {
    final document = html_parser.parse(source);
    final body = (document.body?.text ?? '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final result = <String, dynamic>{};

    final heading = document.querySelector('h1')?.text.trim() ?? '';
    final headingPosition = heading.isEmpty ? -1 : body.indexOf(heading);
    final details = headingPosition >= 0
        ? body.substring(headingPosition + heading.length)
        : body;
    final candidates = <String, RegExp>{
      'Pokemon': RegExp(r'\bPok[eé]mon\b', caseSensitive: false),
      'Trainer': RegExp(r'\bTrainer\b', caseSensitive: false),
      'Energy': RegExp(r'\bEnergy\b', caseSensitive: false),
    };
    String? supertype;
    var firstPosition = details.length + 1;
    for (final entry in candidates.entries) {
      final match = entry.value.firstMatch(details);
      if (match != null && match.start < firstPosition) {
        firstPosition = match.start;
        supertype = entry.key;
      }
    }
    if (supertype != null) result['supertype'] = supertype;

    final knownTypes = <String, String>{
      'grass': 'Grass',
      'fire': 'Fire',
      'water': 'Water',
      'lightning': 'Lightning',
      'electric': 'Lightning',
      'psychic': 'Psychic',
      'fighting': 'Fighting',
      'darkness': 'Darkness',
      'dark': 'Darkness',
      'metal': 'Metal',
      'fairy': 'Fairy',
      'dragon': 'Dragon',
      'colorless': 'Colorless',
    };
    final types = <String>[];
    for (final element in document.querySelectorAll('img[alt], [aria-label], [title]')) {
      final values = [
        element.attributes['alt'],
        element.attributes['aria-label'],
        element.attributes['title'],
      ].whereType<String>();
      for (final value in values) {
        final canonical = knownTypes[value.trim().toLowerCase()];
        if (canonical != null && !types.contains(canonical)) {
          types.add(canonical);
        }
      }
    }
    // Cartas Pokémon possuem um único tipo. Os ícones seguintes na página
    // podem representar fraqueza, resistência ou custo de recuo.
    if (types.isEmpty) {
      final markdownType = RegExp(
        r'Image:\\s*(Grass|Fire|Water|Lightning|Electric|Psychic|Fighting|Darkness|Dark|Metal|Fairy|Dragon|Colorless)',
        caseSensitive: false,
      ).firstMatch(source);
      if (markdownType != null) {
        final canonical = knownTypes[markdownType.group(1)!.toLowerCase()];
        if (canonical != null) types.add(canonical);
      }
    }
    if (types.isNotEmpty) result['types'] = <String>[types.first];

    final hp = RegExp(r'\bHP\s*(\d+)\b', caseSensitive: false)
        .firstMatch(details);
    if (hp != null) result['hitPoints'] = int.tryParse(hp.group(1)!);

    if (supertype == 'Pokemon') {
      final stage = RegExp(
        r'\b(Basic|Stage\s*1|Stage\s*2|Level[- ]?Up|Restored|BREAK|LEGEND|VMAX|VSTAR|V-UNION)\b',
        caseSensitive: false,
      ).firstMatch(details);
      if (stage != null) {
        result['stage'] = stage.group(1)!.replaceAll(RegExp(r'\s+'), ' ');
      }
      final evolves = RegExp(
        r'Evolves from\s+(.+?)(?=\s+(?:Weakness|Resistance|Retreat Cost|Expansion|Card number|Illustrators)\b|$)',
        caseSensitive: false,
      ).firstMatch(details);
      if (evolves != null) {
        result['evolvesFrom'] = evolves.group(1)!.trim();
      }
    }

    if (supertype == 'Trainer') {
      const trainerTypes = <String, String>{
        'pokemon tool': 'Pokemon Tool',
        'supporter': 'Supporter',
        'stadium': 'Stadium',
        'item': 'Item',
      };
      for (final entry in trainerTypes.entries) {
        if (details.toLowerCase().contains(entry.key)) {
          result['trainerSubtype'] = entry.value;
          break;
        }
      }
    }

    if (supertype == 'Energy') {
      if (details.toLowerCase().contains('special energy')) {
        result['energyCategory'] = 'Special';
      } else if (details.toLowerCase().contains('basic energy')) {
        result['energyCategory'] = 'Basic';
      }
      if (types.isNotEmpty) result['energyType'] = types.first;
    }

    final weakness = RegExp(
      r'Weakness\s+([A-Za-z]+)\s*[×x]?\s*(\d+)?',
      caseSensitive: false,
    ).firstMatch(body);
    if (weakness != null) {
      result['weakness'] = {
        'type': weakness.group(1),
        if (weakness.group(2) != null) 'value': int.tryParse(weakness.group(2)!),
      };
    }
    final resistance = RegExp(
      r'Resistance\s+([A-Za-z]+)\s*[−-]?\s*(\d+)?',
      caseSensitive: false,
    ).firstMatch(body);
    if (resistance != null) {
      result['resistance'] = {
        'type': resistance.group(1),
        if (resistance.group(2) != null) 'value': int.tryParse(resistance.group(2)!),
      };
    }

    final retreat = RegExp(
      r'Retreat Cost\s+(.*?)\s+Expansion',
      caseSensitive: false,
    ).firstMatch(body);
    if (retreat != null) {
      final costText = retreat.group(1)!.trim();
      if (costText == '—' || costText == '-') {
        result['retreatCost'] = <String>[];
      } else if (costText.isNotEmpty) {
        final costs = RegExp(
          r'\b(Colorless|Grass|Fire|Water|Lightning|Psychic|Fighting|Darkness|Metal)\b',
          caseSensitive: false,
        ).allMatches(costText).map((match) => match.group(1)).whereType<String>().toList();
        if (costs.isNotEmpty) result['retreatCost'] = costs;
      }
    }

    final pokedex = RegExp(r'Pok[eé]dex\s+#?(\d+)', caseSensitive: false)
        .firstMatch(body);
    if (pokedex != null) {
      result['pokedexNumber'] = int.tryParse(pokedex.group(1)!);
    }
    final regulation = RegExp(r'Regulation mark\s+([A-Z])')
        .firstMatch(body);
    if (regulation != null) result['regulationMark'] = regulation.group(1);

    return result;
  }
}
