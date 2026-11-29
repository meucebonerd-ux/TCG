import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

String _categoryFromName(String name) {
  final value = name.toLowerCase();
  if (value.contains('world championship') || value.contains('worlds')) return 'Mundiais';
  if (value.contains('international') ||
      RegExp(r'\b(laic|naic|euic)\b').hasMatch(value)) {
    return 'Internacionais';
  }
  if (value.contains('regional')) return 'Regionais';
  return 'Outros';
}

DateTime? _limitlessTournamentDate(String raw) {
  final value = raw.trim().replaceAll(',', '');
  final iso = DateTime.tryParse(value);
  if (iso != null) return iso;

  final months = <String, int>{
    'jan': 1, 'january': 1, 'feb': 2, 'february': 2,
    'mar': 3, 'march': 3, 'apr': 4, 'april': 4,
    'may': 5, 'jun': 6, 'june': 6, 'jul': 7, 'july': 7,
    'aug': 8, 'august': 8, 'sep': 9, 'sept': 9, 'september': 9,
    'oct': 10, 'october': 10, 'nov': 11, 'november': 11,
    'dec': 12, 'december': 12,
  };

  var match = RegExp(r'^([A-Za-z]+) (\\d{1,2}) (\\d{4}) {
  final String id;
  final String name;
  final String date;
  final String country;
  final int? players;
  final String winner;
  final String format;
  final String category;

  const LimitlessTournament({
    required this.id,
    required this.name,
    required this.date,
    required this.country,
    required this.players,
    required this.winner,
    required this.format,
    this.category = 'Outros',
  });

  String get url => 'https://limitlesstcg.com/tournaments/$id';

  String get countryFlag {
    final code = country.trim().toUpperCase();
    if (!RegExp(r'^[A-Z]{2}$').hasMatch(code)) return '';
    return String.fromCharCodes(code.codeUnits.map((unit) => unit + 127397));
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'date': date,
        'country': country,
        'players': players,
        'winner': winner,
        'format': format,
        'category': category,
      };

  factory LimitlessTournament.fromJson(Map<String, dynamic> json) =>
      LimitlessTournament(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        date: json['date']?.toString() ?? '',
        country: json['country']?.toString() ?? '',
        players: int.tryParse(json['players']?.toString() ?? ''),
        winner: json['winner']?.toString() ?? '',
        format: json['format']?.toString() ?? '',
        category: json['category']?.toString() ??
            _categoryFromName(json['name']?.toString() ?? ''),
      );
}

@immutable
class LimitlessStanding {
  final int? placing;
  final String player;
  final String country;
  final String deck;
  final String decklistUrl;
  final String deckImageUrl;

  const LimitlessStanding({
    required this.placing,
    required this.player,
    required this.country,
    required this.deck,
    required this.decklistUrl,
    this.deckImageUrl = '',
  });

  Map<String, dynamic> toJson() => {
        'placing': placing,
        'player': player,
        'country': country,
        'deck': deck,
        'decklistUrl': decklistUrl,
        'deckImageUrl': deckImageUrl,
      };

  factory LimitlessStanding.fromJson(Map<String, dynamic> json) =>
      LimitlessStanding(
        placing: int.tryParse(json['placing']?.toString() ?? ''),
        player: json['player']?.toString() ?? '',
        country: json['country']?.toString() ?? '',
        deck: json['deck']?.toString() ?? '',
        decklistUrl: json['decklistUrl']?.toString() ?? '',
        deckImageUrl: json['deckImageUrl']?.toString() ?? '',
      );
}


@immutable
class LimitlessDeckCard {
  final int quantity;
  final String name;
  final String number;
  final String collectionId;
  final String collectionName;
  final String imageUrl;

  const LimitlessDeckCard({
    required this.quantity,
    required this.name,
    required this.number,
    required this.collectionId,
    required this.collectionName,
    this.imageUrl = '',
  });
}

@immutable
class LimitlessCardDeckMatch {
  final LimitlessTournament tournament;
  final LimitlessStanding standing;
  final String decklistUrl;

  const LimitlessCardDeckMatch({
    required this.tournament,
    required this.standing,
    required this.decklistUrl,
  });
}

/// Reads the public, server-rendered pages of the main Limitless TCG database.
/// It intentionally does not call play.limitlesstcg.com or its tournament API.
class LimitlessTcgService {
  LimitlessTcgService({http.Client? client}) : _client = client ?? http.Client();

  static const String _baseUrl = 'https://limitlesstcg.com';
  static const String _eventsCacheKey = 'limitless_events_cache_v2';
  static const String _eventsCacheTimeKey = 'limitless_events_cache_time_v2';
  final http.Client _client;

  Future<String> _getPage(Uri uri) async {
    final response = await _client
        .get(uri, headers: const {
          'User-Agent': 'PokemonTCGManager/1.0 (public tournament database reader)',
          'Accept': 'text/html,application/xhtml+xml',
        })
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw Exception('Limitless respondeu HTTP ${response.statusCode}.');
    }
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }

  Future<List<LimitlessTournament>> fetchTournaments({bool forceRefresh = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString(_eventsCacheKey);
    final savedAt = prefs.getInt(_eventsCacheTimeKey) ?? 0;
    final fresh = DateTime.now().millisecondsSinceEpoch - savedAt < const Duration(hours: 6).inMilliseconds;
    if (!forceRefresh && fresh && cached != null) {
      try {
        final list = (jsonDecode(cached) as List).whereType<Map>()
            .map((item) => LimitlessTournament.fromJson(Map<String, dynamic>.from(item)))
            .where((item) => item.id.isNotEmpty).toList();
        if (list.isNotEmpty) return list;
      } catch (_) {}
    }
    final types = <String>['regional', 'international', 'worlds', 'special', 'national', 'cl'];
    final merged = <String, LimitlessTournament>{};
    for (final type in types) {
      final uri = Uri.parse('$_baseUrl/tournaments').replace(queryParameters: {'time': 'all', 'type': type});
      final html = await _getPage(uri);
      for (final event in parseTournamentList(html)) { merged[event.id] = event; }
    }
    final tournaments = merged.values.toList()..sort((a, b) => b.date.compareTo(a.date));
    if (tournaments.isEmpty) throw Exception('Nenhum torneio reconhecido nas categorias do Limitless.');
    await prefs.setString(_eventsCacheKey, jsonEncode(tournaments.map((item) => item.toJson()).toList()));
    await prefs.setInt(_eventsCacheTimeKey, DateTime.now().millisecondsSinceEpoch);
    return tournaments;
  }

  Future<List<LimitlessStanding>> fetchStandings(String tournamentId) async {
    if (!RegExp(r'^\d+$').hasMatch(tournamentId)) {
      throw ArgumentError.value(tournamentId, 'tournamentId');
    }
    final cacheKey = 'limitless_standings_${tournamentId}_v1';
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString(cacheKey);
    if (cached != null) {
      try {
        final list = (jsonDecode(cached) as List)
            .whereType<Map>()
            .map((item) => LimitlessStanding.fromJson(
                  Map<String, dynamic>.from(item),
                ))
            .toList();
        if (list.isNotEmpty) return list;
      } catch (_) {
        // Ignora cache danificada.
      }
    }

    final page = await _getPage(
      Uri.parse('$_baseUrl/tournaments/$tournamentId'),
    );
    final standings = parseStandings(page);
    if (standings.isNotEmpty) {
      await prefs.setString(
        cacheKey,
        jsonEncode(standings.map((item) => item.toJson()).toList()),
      );
    }
    return standings;
  }


  Future<List<LimitlessDeckCard>> fetchDecklist(String decklistUrl) async {
    final uri = Uri.tryParse(decklistUrl);
    if (uri == null ||
        uri.host != 'limitlesstcg.com' ||
        !uri.path.startsWith('/decks/list/')) {
      throw ArgumentError.value(decklistUrl, 'decklistUrl');
    }
    final prefs = await SharedPreferences.getInstance();
    final cacheKey = 'limitless_decklist_cards_${base64Url.encode(utf8.encode(decklistUrl)).replaceAll('=', '')}';
    final cached = prefs.getString(cacheKey);
    if (cached != null) {
      try {
        final items = (jsonDecode(cached) as List).whereType<Map>();
        return items.map((item) => LimitlessDeckCard(
          quantity: int.tryParse(item['quantity']?.toString() ?? '') ?? 1,
          name: item['name']?.toString() ?? '',
          number: item['number']?.toString() ?? '',
          collectionId: item['collectionId']?.toString() ?? '',
          collectionName: item['collectionName']?.toString() ?? '',
          imageUrl: item['imageUrl']?.toString() ?? '',
        )).toList();
      } catch (_) {}
    }
    final html = await _getPage(uri);
    final parsed = parseDecklist(html);

    // Resolve a imagem pela própria página oficial de cada impressão.
    // Isso evita presumir que todo set/variante usa a mesma convenção de arquivo.
    final resolved = List<LimitlessDeckCard>.from(parsed);
    var nextIndex = 0;
    Future<void> worker() async {
      while (true) {
        final index = nextIndex++;
        if (index >= resolved.length) return;
        final card = resolved[index];
        try {
          final cardUri = Uri.parse(
            '$_baseUrl/cards/${Uri.encodeComponent(card.collectionId)}/'
            '${Uri.encodeComponent(card.number)}',
          );
          final cardHtml = await _getPage(cardUri);
          final document = html_parser.parse(cardHtml);
          // O Limitless usa mais de um provedor para imagens:
          // cartas recentes no CDN próprio e impressões antigas
          // (ex.: Supreme Victors) em images.pokemontcg.io.
          final imageAnchor = document.querySelector(
                'a[href*="limitlesstcg.nyc3.cdn.digitaloceanspaces.com/tpci/"]',
              ) ??
              document.querySelector('a[href*="images.pokemontcg.io/"]') ??
              document.querySelector(
                r'a[href$=".png"], a[href$=".jpg"], a[href$=".webp"]',
              );
          final imageElement = document.querySelector(
            'img[data-src*="limitlesstcg.nyc3.cdn.digitaloceanspaces.com"], '
            'img[src*="limitlesstcg.nyc3.cdn.digitaloceanspaces.com"], '
            'img[data-src*="images.pokemontcg.io/"], '
            'img[src*="images.pokemontcg.io/"]',
          );
          final imageHref = imageAnchor?.attributes['href'] ??
              imageElement?.attributes['data-src'] ??
              imageElement?.attributes['src'] ??
              '';
          final imageUrl = imageHref.isEmpty
              ? card.imageUrl
              : Uri.parse(_baseUrl).resolve(imageHref).toString();
          resolved[index] = LimitlessDeckCard(
            quantity: card.quantity,
            name: card.name,
            number: card.number,
            collectionId: card.collectionId,
            collectionName: card.collectionName,
            imageUrl: imageUrl,
          );
        } catch (_) {
          // Mantém a URL construída como fallback se a página individual falhar.
        }
      }
    }

    await Future.wait(List.generate(
      resolved.length < 4 ? resolved.length : 4,
      (_) => worker(),
    ));
    await prefs.setString(cacheKey, jsonEncode(resolved.map((card) => {
      'quantity': card.quantity,
      'name': card.name,
      'number': card.number,
      'collectionId': card.collectionId,
      'collectionName': card.collectionName,
      'imageUrl': card.imageUrl,
    }).toList()));
    return resolved;
  }

  Future<List<String>> _fetchCardNamesForSearch(String decklistUrl) async {
    final prefs = await SharedPreferences.getInstance();
    final key = 'limitless_search_names_${base64Url.encode(utf8.encode(decklistUrl)).replaceAll('=', '')}';
    final cached = prefs.getStringList(key);
    if (cached != null) return cached;

    // Reuse full decklists downloaded by older app versions/search attempts.
    // This migrates their card names into the lightweight search cache
    // without making another network request.
    final fullCacheKey = 'limitless_decklist_cards_${base64Url.encode(utf8.encode(decklistUrl)).replaceAll('=', '')}';
    final fullCache = prefs.getString(fullCacheKey);
    if (fullCache != null) {
      try {
        final items = (jsonDecode(fullCache) as List).whereType<Map>();
        final names = items
            .map((item) => item['name']?.toString() ?? '')
            .where((name) => name.isNotEmpty)
            .toSet()
            .toList();
        await prefs.setStringList(key, names);
        return names;
      } catch (_) {}
    }

    final uri = Uri.tryParse(decklistUrl);
    if (uri == null || uri.host != 'limitlesstcg.com' || !uri.path.startsWith('/decks/list/')) {
      throw ArgumentError.value(decklistUrl, 'decklistUrl');
    }
    final html = await _getPage(uri);
    final names = parseDecklist(html).map((card) => card.name).where((name) => name.isNotEmpty).toSet().toList();
    await prefs.setStringList(key, names);
    return names;
  }

  Future<List<LimitlessCardDeckMatch>> searchDecksByCard(
    String cardName, {
    void Function(int completed, int total)? onProgress,
  }) async {
    final query = cardName.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    if (query.isEmpty) return [];

    final now = DateTime.now();
    final cutoff = now.subtract(const Duration(days: 365));
    final tournaments = (await fetchTournaments()).where((tournament) {
      final date = _limitlessTournamentDate(tournament.date);
      return date != null && !date.isBefore(cutoff) && !date.isAfter(now);
    }).toList();
    final candidates = <LimitlessCardDeckMatch>[];
    final seenUrls = <String>{};

    // Load tournament standings concurrently instead of waiting for each event.
    var tournamentIndex = 0;
    Future<void> standingsWorker() async {
      while (true) {
        final index = tournamentIndex++;
        if (index >= tournaments.length) return;
        final tournament = tournaments[index];
        try {
          final standings = await fetchStandings(tournament.id);
          for (final standing in standings) {
            final url = standing.decklistUrl;
            if (url.isEmpty || !seenUrls.add(url)) continue;
            candidates.add(LimitlessCardDeckMatch(
              tournament: tournament,
              standing: standing,
              decklistUrl: url,
            ));
          }
        } catch (error) {
          debugPrint('Falha ao ler participantes do torneio ${tournament.id}: $error');
        }
      }
    }

    await Future.wait(List.generate(
      tournaments.length < 12 ? tournaments.length : 12,
      (_) => standingsWorker(),
    ));

    final matches = <LimitlessCardDeckMatch>[];
    var next = 0;
    var completed = 0;
    Future<void> deckWorker() async {
      while (true) {
        final index = next++;
        if (index >= candidates.length) return;
        final candidate = candidates[index];
        try {
          // This endpoint reads only the decklist HTML and caches card names.
          // Do not call fetchDecklist here: it resolves images by requesting
          // every individual card page, which is unnecessary for text search.
          final names = await _fetchCardNamesForSearch(candidate.decklistUrl);
          if (names.any((name) =>
              name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim().contains(query))) {
            matches.add(candidate);
          }
        } catch (error) {
          debugPrint('Falha ao pesquisar deck ${candidate.decklistUrl}: $error');
        } finally {
          completed++;
          onProgress?.call(completed, candidates.length);
        }
      }
    }

    await Future.wait(List.generate(
      candidates.length < 24 ? candidates.length : 24,
      (_) => deckWorker(),
    ));
    return matches;
  }

  @visibleForTesting
  static List<LimitlessDeckCard> parseDecklist(String source) {
    final document = html_parser.parse(source);
    final cards = <LimitlessDeckCard>[];
    final seen = <String>{};

    for (final link in document.querySelectorAll('a[href*="/cards/"]')) {
      final href = link.attributes['href'] ?? '';
      final path = Uri.tryParse(href)?.pathSegments ?? const <String>[];
      if (path.length < 3 || path[path.length - 3] != 'cards') continue;

      final linkText = link.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      var quantity = 0;
      var name = linkText;

      // Current grouped layout may include the quantity in the card link.
      final inlineMatch = RegExp(r'^(\d+)\s+(.+)$').firstMatch(linkText);
      if (inlineMatch != null) {
        quantity = int.tryParse(inlineMatch.group(1) ?? '') ?? 0;
        name = inlineMatch.group(2)?.trim() ?? '';
      }

      // Legacy public decklists keep the quantity in the first table cell.
      if (quantity == 0) {
        dom.Element? row = link.parent;
        while (row != null && row.localName != 'tr') {
          row = row.parent;
        }
        if (row != null) {
          final cells = row.querySelectorAll('td');
          if (cells.isNotEmpty) {
            quantity = int.tryParse(cells.first.text.trim()) ?? 0;
          }
        }
      }

      // Some grouped layouts put the quantity in a nearby wrapper.
      if (quantity == 0) {
        dom.Element? ancestor = link.parent;
        for (var depth = 0; ancestor != null && depth < 4; depth++) {
          final text = ancestor.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          final match = RegExp(r'^(\d+)\s+(.+)$').firstMatch(text);
          if (match != null) {
            quantity = int.tryParse(match.group(1) ?? '') ?? 0;
            if (linkText.isEmpty) name = match.group(2)?.trim() ?? '';
            break;
          }
          ancestor = ancestor.parent;
        }
      }

      if (quantity < 1 || quantity > 60 || name.isEmpty) continue;

      final number = path.last;
      final collectionId = path[path.length - 2];
      final key = '$name|$number|$collectionId';
      if (!seen.add(key)) continue;

      // O HTML da decklist contém um selo da coleção perto do link da carta.
      // Não usar esse IMG: a arte completa vem do CDN oficial do Limitless.
      // O CDN usa sempre três dígitos no número da carta (ex.: 016, 062, 095).
      final normalizedNumber = number.padLeft(3, '0');
      final imageUrl =
          'https://limitlesstcg.nyc3.cdn.digitaloceanspaces.com/tpci/'
          '${collectionId}/${collectionId}_${normalizedNumber}_R_EN.png';

      cards.add(LimitlessDeckCard(
        quantity: quantity,
        name: name,
        number: number,
        collectionId: collectionId,
        collectionName: '',
        imageUrl: imageUrl,
      ));
    }
    return cards;
  }

  @visibleForTesting
  static List<LimitlessTournament> parseTournamentList(String source) {
    final document = html_parser.parse(source);
    final results = <LimitlessTournament>[];
    final seen = <String>{};

    for (final row in document.querySelectorAll('table tr')) {
      final cells = row.querySelectorAll('td');
      if (cells.length < 4) continue;

      dom.Element? tournamentLink;
      for (final anchor in row.querySelectorAll('a[href]')) {
        final href = anchor.attributes['href'] ?? '';
        if (RegExp(r'^/tournaments/\d+/?$').hasMatch(href)) {
          tournamentLink = anchor;
          break;
        }
      }
      if (tournamentLink == null) continue;

      final href = tournamentLink.attributes['href']!;
      final id = RegExp(r'/tournaments/(\d+)').firstMatch(href)?.group(1) ?? '';
      if (id.isEmpty || !seen.add(id)) continue;

      final texts = cells.map((cell) => cell.text.trim()).toList();
      final country = row.querySelector('img[alt]')?.attributes['alt'] ?? '';
      final playerCounts = texts
          .map((value) => int.tryParse(value.replaceAll(',', '').replaceAll('.', '')))
          .whereType<int>()
          .toList();
      final format = texts.firstWhere(
        (value) => value.toLowerCase().contains('standard') ||
            value.toLowerCase().contains('expanded') ||
            value.toLowerCase().contains('gym'),
        orElse: () => '',
      );
      final winner = cells.isNotEmpty ? cells.last.text.trim() : '';

      results.add(LimitlessTournament(
        id: id,
        name: tournamentLink.text.trim(),
        date: cells.first.text.trim(),
        country: country,
        players: playerCounts.isEmpty ? null : playerCounts.last,
        winner: winner,
        format: format,
        category: _categoryFromName(tournamentLink.text.trim()),
      ));
    }
    return results;
  }

  @visibleForTesting
  static List<LimitlessStanding> parseStandings(String source) {
    final document = html_parser.parse(source);
    final results = <LimitlessStanding>[];
    final seen = <String>{};

    for (final row in document.querySelectorAll('table tr')) {
      final cells = row.querySelectorAll('td');
      if (cells.length < 3) continue;
      final placing = int.tryParse(cells.first.text.trim().replaceAll(RegExp(r'[^0-9]'), ''));
      if (placing == null) continue;

      final playerAnchor = row.querySelector('a[href*="/players/"]');
      final player = playerAnchor?.text.trim() ??
          (cells.length > 1 ? cells[1].text.trim() : '');
      if (player.isEmpty || !seen.add('$placing|$player')) continue;

      final deckAnchor = row.querySelector('a[href*="/decks/"]');
      final decklistAnchor = row.querySelector('a[href*="/decks/list/"]');
      final country = row.querySelector('img[alt]')?.attributes['alt'] ?? '';
      dom.Element? deckImage;
      dom.Element? deckNode = deckAnchor;
      for (var depth = 0; deckNode != null && depth < 5; depth++) {
        deckImage ??= deckNode.querySelector('img[data-src], img[src]');
        if (deckImage != null) break;
        deckNode = deckNode.parent;
      }
      final rawDeckImage = deckImage?.attributes['data-src'] ?? deckImage?.attributes['src'] ?? '';
      final deckImageUrl = rawDeckImage.isEmpty ? '' : Uri.parse(_baseUrl).resolve(rawDeckImage).toString();

      results.add(LimitlessStanding(
        placing: placing,
        player: player,
        country: country,
        deck: deckAnchor?.text.trim() ?? '',
        decklistUrl: decklistAnchor == null
            ? ''
            : Uri.parse(_baseUrl).resolve(
                decklistAnchor.attributes['href'] ?? '',
              ).toString(),
        deckImageUrl: deckImageUrl,
      ));
    }
    return results;
  }

  void dispose() => _client.close();
}
).firstMatch(value);
  if (match != null) {
    final month = months[match.group(1)!.toLowerCase()];
    if (month != null) {
      return DateTime(int.parse(match.group(3)!), month, int.parse(match.group(2)!));
    }
  }

  match = RegExp(r'^(\\d{1,2}) ([A-Za-z]+) (\\d{4}) {
  final String id;
  final String name;
  final String date;
  final String country;
  final int? players;
  final String winner;
  final String format;
  final String category;

  const LimitlessTournament({
    required this.id,
    required this.name,
    required this.date,
    required this.country,
    required this.players,
    required this.winner,
    required this.format,
    this.category = 'Outros',
  });

  String get url => 'https://limitlesstcg.com/tournaments/$id';

  String get countryFlag {
    final code = country.trim().toUpperCase();
    if (!RegExp(r'^[A-Z]{2}$').hasMatch(code)) return '';
    return String.fromCharCodes(code.codeUnits.map((unit) => unit + 127397));
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'date': date,
        'country': country,
        'players': players,
        'winner': winner,
        'format': format,
        'category': category,
      };

  factory LimitlessTournament.fromJson(Map<String, dynamic> json) =>
      LimitlessTournament(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        date: json['date']?.toString() ?? '',
        country: json['country']?.toString() ?? '',
        players: int.tryParse(json['players']?.toString() ?? ''),
        winner: json['winner']?.toString() ?? '',
        format: json['format']?.toString() ?? '',
        category: json['category']?.toString() ??
            _categoryFromName(json['name']?.toString() ?? ''),
      );
}

@immutable
class LimitlessStanding {
  final int? placing;
  final String player;
  final String country;
  final String deck;
  final String decklistUrl;
  final String deckImageUrl;

  const LimitlessStanding({
    required this.placing,
    required this.player,
    required this.country,
    required this.deck,
    required this.decklistUrl,
    this.deckImageUrl = '',
  });

  Map<String, dynamic> toJson() => {
        'placing': placing,
        'player': player,
        'country': country,
        'deck': deck,
        'decklistUrl': decklistUrl,
        'deckImageUrl': deckImageUrl,
      };

  factory LimitlessStanding.fromJson(Map<String, dynamic> json) =>
      LimitlessStanding(
        placing: int.tryParse(json['placing']?.toString() ?? ''),
        player: json['player']?.toString() ?? '',
        country: json['country']?.toString() ?? '',
        deck: json['deck']?.toString() ?? '',
        decklistUrl: json['decklistUrl']?.toString() ?? '',
        deckImageUrl: json['deckImageUrl']?.toString() ?? '',
      );
}


@immutable
class LimitlessDeckCard {
  final int quantity;
  final String name;
  final String number;
  final String collectionId;
  final String collectionName;
  final String imageUrl;

  const LimitlessDeckCard({
    required this.quantity,
    required this.name,
    required this.number,
    required this.collectionId,
    required this.collectionName,
    this.imageUrl = '',
  });
}

@immutable
class LimitlessCardDeckMatch {
  final LimitlessTournament tournament;
  final LimitlessStanding standing;
  final String decklistUrl;

  const LimitlessCardDeckMatch({
    required this.tournament,
    required this.standing,
    required this.decklistUrl,
  });
}

/// Reads the public, server-rendered pages of the main Limitless TCG database.
/// It intentionally does not call play.limitlesstcg.com or its tournament API.
class LimitlessTcgService {
  LimitlessTcgService({http.Client? client}) : _client = client ?? http.Client();

  static const String _baseUrl = 'https://limitlesstcg.com';
  static const String _eventsCacheKey = 'limitless_events_cache_v2';
  static const String _eventsCacheTimeKey = 'limitless_events_cache_time_v2';
  final http.Client _client;

  Future<String> _getPage(Uri uri) async {
    final response = await _client
        .get(uri, headers: const {
          'User-Agent': 'PokemonTCGManager/1.0 (public tournament database reader)',
          'Accept': 'text/html,application/xhtml+xml',
        })
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw Exception('Limitless respondeu HTTP ${response.statusCode}.');
    }
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }

  Future<List<LimitlessTournament>> fetchTournaments({bool forceRefresh = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString(_eventsCacheKey);
    final savedAt = prefs.getInt(_eventsCacheTimeKey) ?? 0;
    final fresh = DateTime.now().millisecondsSinceEpoch - savedAt < const Duration(hours: 6).inMilliseconds;
    if (!forceRefresh && fresh && cached != null) {
      try {
        final list = (jsonDecode(cached) as List).whereType<Map>()
            .map((item) => LimitlessTournament.fromJson(Map<String, dynamic>.from(item)))
            .where((item) => item.id.isNotEmpty).toList();
        if (list.isNotEmpty) return list;
      } catch (_) {}
    }
    final types = <String>['regional', 'international', 'worlds', 'special', 'national', 'cl'];
    final merged = <String, LimitlessTournament>{};
    for (final type in types) {
      final uri = Uri.parse('$_baseUrl/tournaments').replace(queryParameters: {'time': 'all', 'type': type});
      final html = await _getPage(uri);
      for (final event in parseTournamentList(html)) { merged[event.id] = event; }
    }
    final tournaments = merged.values.toList()..sort((a, b) => b.date.compareTo(a.date));
    if (tournaments.isEmpty) throw Exception('Nenhum torneio reconhecido nas categorias do Limitless.');
    await prefs.setString(_eventsCacheKey, jsonEncode(tournaments.map((item) => item.toJson()).toList()));
    await prefs.setInt(_eventsCacheTimeKey, DateTime.now().millisecondsSinceEpoch);
    return tournaments;
  }

  Future<List<LimitlessStanding>> fetchStandings(String tournamentId) async {
    if (!RegExp(r'^\d+$').hasMatch(tournamentId)) {
      throw ArgumentError.value(tournamentId, 'tournamentId');
    }
    final cacheKey = 'limitless_standings_${tournamentId}_v1';
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString(cacheKey);
    if (cached != null) {
      try {
        final list = (jsonDecode(cached) as List)
            .whereType<Map>()
            .map((item) => LimitlessStanding.fromJson(
                  Map<String, dynamic>.from(item),
                ))
            .toList();
        if (list.isNotEmpty) return list;
      } catch (_) {
        // Ignora cache danificada.
      }
    }

    final page = await _getPage(
      Uri.parse('$_baseUrl/tournaments/$tournamentId'),
    );
    final standings = parseStandings(page);
    if (standings.isNotEmpty) {
      await prefs.setString(
        cacheKey,
        jsonEncode(standings.map((item) => item.toJson()).toList()),
      );
    }
    return standings;
  }


  Future<List<LimitlessDeckCard>> fetchDecklist(String decklistUrl) async {
    final uri = Uri.tryParse(decklistUrl);
    if (uri == null ||
        uri.host != 'limitlesstcg.com' ||
        !uri.path.startsWith('/decks/list/')) {
      throw ArgumentError.value(decklistUrl, 'decklistUrl');
    }
    final prefs = await SharedPreferences.getInstance();
    final cacheKey = 'limitless_decklist_cards_${base64Url.encode(utf8.encode(decklistUrl)).replaceAll('=', '')}';
    final cached = prefs.getString(cacheKey);
    if (cached != null) {
      try {
        final items = (jsonDecode(cached) as List).whereType<Map>();
        return items.map((item) => LimitlessDeckCard(
          quantity: int.tryParse(item['quantity']?.toString() ?? '') ?? 1,
          name: item['name']?.toString() ?? '',
          number: item['number']?.toString() ?? '',
          collectionId: item['collectionId']?.toString() ?? '',
          collectionName: item['collectionName']?.toString() ?? '',
          imageUrl: item['imageUrl']?.toString() ?? '',
        )).toList();
      } catch (_) {}
    }
    final html = await _getPage(uri);
    final parsed = parseDecklist(html);

    // Resolve a imagem pela própria página oficial de cada impressão.
    // Isso evita presumir que todo set/variante usa a mesma convenção de arquivo.
    final resolved = List<LimitlessDeckCard>.from(parsed);
    var nextIndex = 0;
    Future<void> worker() async {
      while (true) {
        final index = nextIndex++;
        if (index >= resolved.length) return;
        final card = resolved[index];
        try {
          final cardUri = Uri.parse(
            '$_baseUrl/cards/${Uri.encodeComponent(card.collectionId)}/'
            '${Uri.encodeComponent(card.number)}',
          );
          final cardHtml = await _getPage(cardUri);
          final document = html_parser.parse(cardHtml);
          // O Limitless usa mais de um provedor para imagens:
          // cartas recentes no CDN próprio e impressões antigas
          // (ex.: Supreme Victors) em images.pokemontcg.io.
          final imageAnchor = document.querySelector(
                'a[href*="limitlesstcg.nyc3.cdn.digitaloceanspaces.com/tpci/"]',
              ) ??
              document.querySelector('a[href*="images.pokemontcg.io/"]') ??
              document.querySelector(
                r'a[href$=".png"], a[href$=".jpg"], a[href$=".webp"]',
              );
          final imageElement = document.querySelector(
            'img[data-src*="limitlesstcg.nyc3.cdn.digitaloceanspaces.com"], '
            'img[src*="limitlesstcg.nyc3.cdn.digitaloceanspaces.com"], '
            'img[data-src*="images.pokemontcg.io/"], '
            'img[src*="images.pokemontcg.io/"]',
          );
          final imageHref = imageAnchor?.attributes['href'] ??
              imageElement?.attributes['data-src'] ??
              imageElement?.attributes['src'] ??
              '';
          final imageUrl = imageHref.isEmpty
              ? card.imageUrl
              : Uri.parse(_baseUrl).resolve(imageHref).toString();
          resolved[index] = LimitlessDeckCard(
            quantity: card.quantity,
            name: card.name,
            number: card.number,
            collectionId: card.collectionId,
            collectionName: card.collectionName,
            imageUrl: imageUrl,
          );
        } catch (_) {
          // Mantém a URL construída como fallback se a página individual falhar.
        }
      }
    }

    await Future.wait(List.generate(
      resolved.length < 4 ? resolved.length : 4,
      (_) => worker(),
    ));
    await prefs.setString(cacheKey, jsonEncode(resolved.map((card) => {
      'quantity': card.quantity,
      'name': card.name,
      'number': card.number,
      'collectionId': card.collectionId,
      'collectionName': card.collectionName,
      'imageUrl': card.imageUrl,
    }).toList()));
    return resolved;
  }

  Future<List<String>> _fetchCardNamesForSearch(String decklistUrl) async {
    final prefs = await SharedPreferences.getInstance();
    final key = 'limitless_search_names_${base64Url.encode(utf8.encode(decklistUrl)).replaceAll('=', '')}';
    final cached = prefs.getStringList(key);
    if (cached != null) return cached;

    // Reuse full decklists downloaded by older app versions/search attempts.
    // This migrates their card names into the lightweight search cache
    // without making another network request.
    final fullCacheKey = 'limitless_decklist_cards_${base64Url.encode(utf8.encode(decklistUrl)).replaceAll('=', '')}';
    final fullCache = prefs.getString(fullCacheKey);
    if (fullCache != null) {
      try {
        final items = (jsonDecode(fullCache) as List).whereType<Map>();
        final names = items
            .map((item) => item['name']?.toString() ?? '')
            .where((name) => name.isNotEmpty)
            .toSet()
            .toList();
        await prefs.setStringList(key, names);
        return names;
      } catch (_) {}
    }

    final uri = Uri.tryParse(decklistUrl);
    if (uri == null || uri.host != 'limitlesstcg.com' || !uri.path.startsWith('/decks/list/')) {
      throw ArgumentError.value(decklistUrl, 'decklistUrl');
    }
    final html = await _getPage(uri);
    final names = parseDecklist(html).map((card) => card.name).where((name) => name.isNotEmpty).toSet().toList();
    await prefs.setStringList(key, names);
    return names;
  }

  Future<List<LimitlessCardDeckMatch>> searchDecksByCard(
    String cardName, {
    void Function(int completed, int total)? onProgress,
  }) async {
    final query = cardName.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    if (query.isEmpty) return [];

    final tournaments = await fetchTournaments();
    final candidates = <LimitlessCardDeckMatch>[];
    final seenUrls = <String>{};

    // Load tournament standings concurrently instead of waiting for each event.
    var tournamentIndex = 0;
    Future<void> standingsWorker() async {
      while (true) {
        final index = tournamentIndex++;
        if (index >= tournaments.length) return;
        final tournament = tournaments[index];
        try {
          final standings = await fetchStandings(tournament.id);
          for (final standing in standings) {
            final url = standing.decklistUrl;
            if (url.isEmpty || !seenUrls.add(url)) continue;
            candidates.add(LimitlessCardDeckMatch(
              tournament: tournament,
              standing: standing,
              decklistUrl: url,
            ));
          }
        } catch (error) {
          debugPrint('Falha ao ler participantes do torneio ${tournament.id}: $error');
        }
      }
    }

    await Future.wait(List.generate(
      tournaments.length < 12 ? tournaments.length : 12,
      (_) => standingsWorker(),
    ));

    final matches = <LimitlessCardDeckMatch>[];
    var next = 0;
    var completed = 0;
    Future<void> deckWorker() async {
      while (true) {
        final index = next++;
        if (index >= candidates.length) return;
        final candidate = candidates[index];
        try {
          // This endpoint reads only the decklist HTML and caches card names.
          // Do not call fetchDecklist here: it resolves images by requesting
          // every individual card page, which is unnecessary for text search.
          final names = await _fetchCardNamesForSearch(candidate.decklistUrl);
          if (names.any((name) =>
              name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim().contains(query))) {
            matches.add(candidate);
          }
        } catch (error) {
          debugPrint('Falha ao pesquisar deck ${candidate.decklistUrl}: $error');
        } finally {
          completed++;
          onProgress?.call(completed, candidates.length);
        }
      }
    }

    await Future.wait(List.generate(
      candidates.length < 24 ? candidates.length : 24,
      (_) => deckWorker(),
    ));
    return matches;
  }

  @visibleForTesting
  static List<LimitlessDeckCard> parseDecklist(String source) {
    final document = html_parser.parse(source);
    final cards = <LimitlessDeckCard>[];
    final seen = <String>{};

    for (final link in document.querySelectorAll('a[href*="/cards/"]')) {
      final href = link.attributes['href'] ?? '';
      final path = Uri.tryParse(href)?.pathSegments ?? const <String>[];
      if (path.length < 3 || path[path.length - 3] != 'cards') continue;

      final linkText = link.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      var quantity = 0;
      var name = linkText;

      // Current grouped layout may include the quantity in the card link.
      final inlineMatch = RegExp(r'^(\d+)\s+(.+)$').firstMatch(linkText);
      if (inlineMatch != null) {
        quantity = int.tryParse(inlineMatch.group(1) ?? '') ?? 0;
        name = inlineMatch.group(2)?.trim() ?? '';
      }

      // Legacy public decklists keep the quantity in the first table cell.
      if (quantity == 0) {
        dom.Element? row = link.parent;
        while (row != null && row.localName != 'tr') {
          row = row.parent;
        }
        if (row != null) {
          final cells = row.querySelectorAll('td');
          if (cells.isNotEmpty) {
            quantity = int.tryParse(cells.first.text.trim()) ?? 0;
          }
        }
      }

      // Some grouped layouts put the quantity in a nearby wrapper.
      if (quantity == 0) {
        dom.Element? ancestor = link.parent;
        for (var depth = 0; ancestor != null && depth < 4; depth++) {
          final text = ancestor.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          final match = RegExp(r'^(\d+)\s+(.+)$').firstMatch(text);
          if (match != null) {
            quantity = int.tryParse(match.group(1) ?? '') ?? 0;
            if (linkText.isEmpty) name = match.group(2)?.trim() ?? '';
            break;
          }
          ancestor = ancestor.parent;
        }
      }

      if (quantity < 1 || quantity > 60 || name.isEmpty) continue;

      final number = path.last;
      final collectionId = path[path.length - 2];
      final key = '$name|$number|$collectionId';
      if (!seen.add(key)) continue;

      // O HTML da decklist contém um selo da coleção perto do link da carta.
      // Não usar esse IMG: a arte completa vem do CDN oficial do Limitless.
      // O CDN usa sempre três dígitos no número da carta (ex.: 016, 062, 095).
      final normalizedNumber = number.padLeft(3, '0');
      final imageUrl =
          'https://limitlesstcg.nyc3.cdn.digitaloceanspaces.com/tpci/'
          '${collectionId}/${collectionId}_${normalizedNumber}_R_EN.png';

      cards.add(LimitlessDeckCard(
        quantity: quantity,
        name: name,
        number: number,
        collectionId: collectionId,
        collectionName: '',
        imageUrl: imageUrl,
      ));
    }
    return cards;
  }

  @visibleForTesting
  static List<LimitlessTournament> parseTournamentList(String source) {
    final document = html_parser.parse(source);
    final results = <LimitlessTournament>[];
    final seen = <String>{};

    for (final row in document.querySelectorAll('table tr')) {
      final cells = row.querySelectorAll('td');
      if (cells.length < 4) continue;

      dom.Element? tournamentLink;
      for (final anchor in row.querySelectorAll('a[href]')) {
        final href = anchor.attributes['href'] ?? '';
        if (RegExp(r'^/tournaments/\d+/?$').hasMatch(href)) {
          tournamentLink = anchor;
          break;
        }
      }
      if (tournamentLink == null) continue;

      final href = tournamentLink.attributes['href']!;
      final id = RegExp(r'/tournaments/(\d+)').firstMatch(href)?.group(1) ?? '';
      if (id.isEmpty || !seen.add(id)) continue;

      final texts = cells.map((cell) => cell.text.trim()).toList();
      final country = row.querySelector('img[alt]')?.attributes['alt'] ?? '';
      final playerCounts = texts
          .map((value) => int.tryParse(value.replaceAll(',', '').replaceAll('.', '')))
          .whereType<int>()
          .toList();
      final format = texts.firstWhere(
        (value) => value.toLowerCase().contains('standard') ||
            value.toLowerCase().contains('expanded') ||
            value.toLowerCase().contains('gym'),
        orElse: () => '',
      );
      final winner = cells.isNotEmpty ? cells.last.text.trim() : '';

      results.add(LimitlessTournament(
        id: id,
        name: tournamentLink.text.trim(),
        date: cells.first.text.trim(),
        country: country,
        players: playerCounts.isEmpty ? null : playerCounts.last,
        winner: winner,
        format: format,
        category: _categoryFromName(tournamentLink.text.trim()),
      ));
    }
    return results;
  }

  @visibleForTesting
  static List<LimitlessStanding> parseStandings(String source) {
    final document = html_parser.parse(source);
    final results = <LimitlessStanding>[];
    final seen = <String>{};

    for (final row in document.querySelectorAll('table tr')) {
      final cells = row.querySelectorAll('td');
      if (cells.length < 3) continue;
      final placing = int.tryParse(cells.first.text.trim().replaceAll(RegExp(r'[^0-9]'), ''));
      if (placing == null) continue;

      final playerAnchor = row.querySelector('a[href*="/players/"]');
      final player = playerAnchor?.text.trim() ??
          (cells.length > 1 ? cells[1].text.trim() : '');
      if (player.isEmpty || !seen.add('$placing|$player')) continue;

      final deckAnchor = row.querySelector('a[href*="/decks/"]');
      final decklistAnchor = row.querySelector('a[href*="/decks/list/"]');
      final country = row.querySelector('img[alt]')?.attributes['alt'] ?? '';
      dom.Element? deckImage;
      dom.Element? deckNode = deckAnchor;
      for (var depth = 0; deckNode != null && depth < 5; depth++) {
        deckImage ??= deckNode.querySelector('img[data-src], img[src]');
        if (deckImage != null) break;
        deckNode = deckNode.parent;
      }
      final rawDeckImage = deckImage?.attributes['data-src'] ?? deckImage?.attributes['src'] ?? '';
      final deckImageUrl = rawDeckImage.isEmpty ? '' : Uri.parse(_baseUrl).resolve(rawDeckImage).toString();

      results.add(LimitlessStanding(
        placing: placing,
        player: player,
        country: country,
        deck: deckAnchor?.text.trim() ?? '',
        decklistUrl: decklistAnchor == null
            ? ''
            : Uri.parse(_baseUrl).resolve(
                decklistAnchor.attributes['href'] ?? '',
              ).toString(),
        deckImageUrl: deckImageUrl,
      ));
    }
    return results;
  }

  void dispose() => _client.close();
}
).firstMatch(value);
  if (match != null) {
    final month = months[match.group(2)!.toLowerCase()];
    if (month != null) {
      return DateTime(int.parse(match.group(3)!), month, int.parse(match.group(1)!));
    }
  }

  match = RegExp(r'^(\\d{1,2})[./-](\\d{1,2})[./-](\\d{4}) {
  final String id;
  final String name;
  final String date;
  final String country;
  final int? players;
  final String winner;
  final String format;
  final String category;

  const LimitlessTournament({
    required this.id,
    required this.name,
    required this.date,
    required this.country,
    required this.players,
    required this.winner,
    required this.format,
    this.category = 'Outros',
  });

  String get url => 'https://limitlesstcg.com/tournaments/$id';

  String get countryFlag {
    final code = country.trim().toUpperCase();
    if (!RegExp(r'^[A-Z]{2}$').hasMatch(code)) return '';
    return String.fromCharCodes(code.codeUnits.map((unit) => unit + 127397));
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'date': date,
        'country': country,
        'players': players,
        'winner': winner,
        'format': format,
        'category': category,
      };

  factory LimitlessTournament.fromJson(Map<String, dynamic> json) =>
      LimitlessTournament(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        date: json['date']?.toString() ?? '',
        country: json['country']?.toString() ?? '',
        players: int.tryParse(json['players']?.toString() ?? ''),
        winner: json['winner']?.toString() ?? '',
        format: json['format']?.toString() ?? '',
        category: json['category']?.toString() ??
            _categoryFromName(json['name']?.toString() ?? ''),
      );
}

@immutable
class LimitlessStanding {
  final int? placing;
  final String player;
  final String country;
  final String deck;
  final String decklistUrl;
  final String deckImageUrl;

  const LimitlessStanding({
    required this.placing,
    required this.player,
    required this.country,
    required this.deck,
    required this.decklistUrl,
    this.deckImageUrl = '',
  });

  Map<String, dynamic> toJson() => {
        'placing': placing,
        'player': player,
        'country': country,
        'deck': deck,
        'decklistUrl': decklistUrl,
        'deckImageUrl': deckImageUrl,
      };

  factory LimitlessStanding.fromJson(Map<String, dynamic> json) =>
      LimitlessStanding(
        placing: int.tryParse(json['placing']?.toString() ?? ''),
        player: json['player']?.toString() ?? '',
        country: json['country']?.toString() ?? '',
        deck: json['deck']?.toString() ?? '',
        decklistUrl: json['decklistUrl']?.toString() ?? '',
        deckImageUrl: json['deckImageUrl']?.toString() ?? '',
      );
}


@immutable
class LimitlessDeckCard {
  final int quantity;
  final String name;
  final String number;
  final String collectionId;
  final String collectionName;
  final String imageUrl;

  const LimitlessDeckCard({
    required this.quantity,
    required this.name,
    required this.number,
    required this.collectionId,
    required this.collectionName,
    this.imageUrl = '',
  });
}

@immutable
class LimitlessCardDeckMatch {
  final LimitlessTournament tournament;
  final LimitlessStanding standing;
  final String decklistUrl;

  const LimitlessCardDeckMatch({
    required this.tournament,
    required this.standing,
    required this.decklistUrl,
  });
}

/// Reads the public, server-rendered pages of the main Limitless TCG database.
/// It intentionally does not call play.limitlesstcg.com or its tournament API.
class LimitlessTcgService {
  LimitlessTcgService({http.Client? client}) : _client = client ?? http.Client();

  static const String _baseUrl = 'https://limitlesstcg.com';
  static const String _eventsCacheKey = 'limitless_events_cache_v2';
  static const String _eventsCacheTimeKey = 'limitless_events_cache_time_v2';
  final http.Client _client;

  Future<String> _getPage(Uri uri) async {
    final response = await _client
        .get(uri, headers: const {
          'User-Agent': 'PokemonTCGManager/1.0 (public tournament database reader)',
          'Accept': 'text/html,application/xhtml+xml',
        })
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw Exception('Limitless respondeu HTTP ${response.statusCode}.');
    }
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }

  Future<List<LimitlessTournament>> fetchTournaments({bool forceRefresh = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString(_eventsCacheKey);
    final savedAt = prefs.getInt(_eventsCacheTimeKey) ?? 0;
    final fresh = DateTime.now().millisecondsSinceEpoch - savedAt < const Duration(hours: 6).inMilliseconds;
    if (!forceRefresh && fresh && cached != null) {
      try {
        final list = (jsonDecode(cached) as List).whereType<Map>()
            .map((item) => LimitlessTournament.fromJson(Map<String, dynamic>.from(item)))
            .where((item) => item.id.isNotEmpty).toList();
        if (list.isNotEmpty) return list;
      } catch (_) {}
    }
    final types = <String>['regional', 'international', 'worlds', 'special', 'national', 'cl'];
    final merged = <String, LimitlessTournament>{};
    for (final type in types) {
      final uri = Uri.parse('$_baseUrl/tournaments').replace(queryParameters: {'time': 'all', 'type': type});
      final html = await _getPage(uri);
      for (final event in parseTournamentList(html)) { merged[event.id] = event; }
    }
    final tournaments = merged.values.toList()..sort((a, b) => b.date.compareTo(a.date));
    if (tournaments.isEmpty) throw Exception('Nenhum torneio reconhecido nas categorias do Limitless.');
    await prefs.setString(_eventsCacheKey, jsonEncode(tournaments.map((item) => item.toJson()).toList()));
    await prefs.setInt(_eventsCacheTimeKey, DateTime.now().millisecondsSinceEpoch);
    return tournaments;
  }

  Future<List<LimitlessStanding>> fetchStandings(String tournamentId) async {
    if (!RegExp(r'^\d+$').hasMatch(tournamentId)) {
      throw ArgumentError.value(tournamentId, 'tournamentId');
    }
    final cacheKey = 'limitless_standings_${tournamentId}_v1';
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString(cacheKey);
    if (cached != null) {
      try {
        final list = (jsonDecode(cached) as List)
            .whereType<Map>()
            .map((item) => LimitlessStanding.fromJson(
                  Map<String, dynamic>.from(item),
                ))
            .toList();
        if (list.isNotEmpty) return list;
      } catch (_) {
        // Ignora cache danificada.
      }
    }

    final page = await _getPage(
      Uri.parse('$_baseUrl/tournaments/$tournamentId'),
    );
    final standings = parseStandings(page);
    if (standings.isNotEmpty) {
      await prefs.setString(
        cacheKey,
        jsonEncode(standings.map((item) => item.toJson()).toList()),
      );
    }
    return standings;
  }


  Future<List<LimitlessDeckCard>> fetchDecklist(String decklistUrl) async {
    final uri = Uri.tryParse(decklistUrl);
    if (uri == null ||
        uri.host != 'limitlesstcg.com' ||
        !uri.path.startsWith('/decks/list/')) {
      throw ArgumentError.value(decklistUrl, 'decklistUrl');
    }
    final prefs = await SharedPreferences.getInstance();
    final cacheKey = 'limitless_decklist_cards_${base64Url.encode(utf8.encode(decklistUrl)).replaceAll('=', '')}';
    final cached = prefs.getString(cacheKey);
    if (cached != null) {
      try {
        final items = (jsonDecode(cached) as List).whereType<Map>();
        return items.map((item) => LimitlessDeckCard(
          quantity: int.tryParse(item['quantity']?.toString() ?? '') ?? 1,
          name: item['name']?.toString() ?? '',
          number: item['number']?.toString() ?? '',
          collectionId: item['collectionId']?.toString() ?? '',
          collectionName: item['collectionName']?.toString() ?? '',
          imageUrl: item['imageUrl']?.toString() ?? '',
        )).toList();
      } catch (_) {}
    }
    final html = await _getPage(uri);
    final parsed = parseDecklist(html);

    // Resolve a imagem pela própria página oficial de cada impressão.
    // Isso evita presumir que todo set/variante usa a mesma convenção de arquivo.
    final resolved = List<LimitlessDeckCard>.from(parsed);
    var nextIndex = 0;
    Future<void> worker() async {
      while (true) {
        final index = nextIndex++;
        if (index >= resolved.length) return;
        final card = resolved[index];
        try {
          final cardUri = Uri.parse(
            '$_baseUrl/cards/${Uri.encodeComponent(card.collectionId)}/'
            '${Uri.encodeComponent(card.number)}',
          );
          final cardHtml = await _getPage(cardUri);
          final document = html_parser.parse(cardHtml);
          // O Limitless usa mais de um provedor para imagens:
          // cartas recentes no CDN próprio e impressões antigas
          // (ex.: Supreme Victors) em images.pokemontcg.io.
          final imageAnchor = document.querySelector(
                'a[href*="limitlesstcg.nyc3.cdn.digitaloceanspaces.com/tpci/"]',
              ) ??
              document.querySelector('a[href*="images.pokemontcg.io/"]') ??
              document.querySelector(
                r'a[href$=".png"], a[href$=".jpg"], a[href$=".webp"]',
              );
          final imageElement = document.querySelector(
            'img[data-src*="limitlesstcg.nyc3.cdn.digitaloceanspaces.com"], '
            'img[src*="limitlesstcg.nyc3.cdn.digitaloceanspaces.com"], '
            'img[data-src*="images.pokemontcg.io/"], '
            'img[src*="images.pokemontcg.io/"]',
          );
          final imageHref = imageAnchor?.attributes['href'] ??
              imageElement?.attributes['data-src'] ??
              imageElement?.attributes['src'] ??
              '';
          final imageUrl = imageHref.isEmpty
              ? card.imageUrl
              : Uri.parse(_baseUrl).resolve(imageHref).toString();
          resolved[index] = LimitlessDeckCard(
            quantity: card.quantity,
            name: card.name,
            number: card.number,
            collectionId: card.collectionId,
            collectionName: card.collectionName,
            imageUrl: imageUrl,
          );
        } catch (_) {
          // Mantém a URL construída como fallback se a página individual falhar.
        }
      }
    }

    await Future.wait(List.generate(
      resolved.length < 4 ? resolved.length : 4,
      (_) => worker(),
    ));
    await prefs.setString(cacheKey, jsonEncode(resolved.map((card) => {
      'quantity': card.quantity,
      'name': card.name,
      'number': card.number,
      'collectionId': card.collectionId,
      'collectionName': card.collectionName,
      'imageUrl': card.imageUrl,
    }).toList()));
    return resolved;
  }

  Future<List<String>> _fetchCardNamesForSearch(String decklistUrl) async {
    final prefs = await SharedPreferences.getInstance();
    final key = 'limitless_search_names_${base64Url.encode(utf8.encode(decklistUrl)).replaceAll('=', '')}';
    final cached = prefs.getStringList(key);
    if (cached != null) return cached;

    // Reuse full decklists downloaded by older app versions/search attempts.
    // This migrates their card names into the lightweight search cache
    // without making another network request.
    final fullCacheKey = 'limitless_decklist_cards_${base64Url.encode(utf8.encode(decklistUrl)).replaceAll('=', '')}';
    final fullCache = prefs.getString(fullCacheKey);
    if (fullCache != null) {
      try {
        final items = (jsonDecode(fullCache) as List).whereType<Map>();
        final names = items
            .map((item) => item['name']?.toString() ?? '')
            .where((name) => name.isNotEmpty)
            .toSet()
            .toList();
        await prefs.setStringList(key, names);
        return names;
      } catch (_) {}
    }

    final uri = Uri.tryParse(decklistUrl);
    if (uri == null || uri.host != 'limitlesstcg.com' || !uri.path.startsWith('/decks/list/')) {
      throw ArgumentError.value(decklistUrl, 'decklistUrl');
    }
    final html = await _getPage(uri);
    final names = parseDecklist(html).map((card) => card.name).where((name) => name.isNotEmpty).toSet().toList();
    await prefs.setStringList(key, names);
    return names;
  }

  Future<List<LimitlessCardDeckMatch>> searchDecksByCard(
    String cardName, {
    void Function(int completed, int total)? onProgress,
  }) async {
    final query = cardName.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    if (query.isEmpty) return [];

    final tournaments = await fetchTournaments();
    final candidates = <LimitlessCardDeckMatch>[];
    final seenUrls = <String>{};

    // Load tournament standings concurrently instead of waiting for each event.
    var tournamentIndex = 0;
    Future<void> standingsWorker() async {
      while (true) {
        final index = tournamentIndex++;
        if (index >= tournaments.length) return;
        final tournament = tournaments[index];
        try {
          final standings = await fetchStandings(tournament.id);
          for (final standing in standings) {
            final url = standing.decklistUrl;
            if (url.isEmpty || !seenUrls.add(url)) continue;
            candidates.add(LimitlessCardDeckMatch(
              tournament: tournament,
              standing: standing,
              decklistUrl: url,
            ));
          }
        } catch (error) {
          debugPrint('Falha ao ler participantes do torneio ${tournament.id}: $error');
        }
      }
    }

    await Future.wait(List.generate(
      tournaments.length < 12 ? tournaments.length : 12,
      (_) => standingsWorker(),
    ));

    final matches = <LimitlessCardDeckMatch>[];
    var next = 0;
    var completed = 0;
    Future<void> deckWorker() async {
      while (true) {
        final index = next++;
        if (index >= candidates.length) return;
        final candidate = candidates[index];
        try {
          // This endpoint reads only the decklist HTML and caches card names.
          // Do not call fetchDecklist here: it resolves images by requesting
          // every individual card page, which is unnecessary for text search.
          final names = await _fetchCardNamesForSearch(candidate.decklistUrl);
          if (names.any((name) =>
              name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim().contains(query))) {
            matches.add(candidate);
          }
        } catch (error) {
          debugPrint('Falha ao pesquisar deck ${candidate.decklistUrl}: $error');
        } finally {
          completed++;
          onProgress?.call(completed, candidates.length);
        }
      }
    }

    await Future.wait(List.generate(
      candidates.length < 24 ? candidates.length : 24,
      (_) => deckWorker(),
    ));
    return matches;
  }

  @visibleForTesting
  static List<LimitlessDeckCard> parseDecklist(String source) {
    final document = html_parser.parse(source);
    final cards = <LimitlessDeckCard>[];
    final seen = <String>{};

    for (final link in document.querySelectorAll('a[href*="/cards/"]')) {
      final href = link.attributes['href'] ?? '';
      final path = Uri.tryParse(href)?.pathSegments ?? const <String>[];
      if (path.length < 3 || path[path.length - 3] != 'cards') continue;

      final linkText = link.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      var quantity = 0;
      var name = linkText;

      // Current grouped layout may include the quantity in the card link.
      final inlineMatch = RegExp(r'^(\d+)\s+(.+)$').firstMatch(linkText);
      if (inlineMatch != null) {
        quantity = int.tryParse(inlineMatch.group(1) ?? '') ?? 0;
        name = inlineMatch.group(2)?.trim() ?? '';
      }

      // Legacy public decklists keep the quantity in the first table cell.
      if (quantity == 0) {
        dom.Element? row = link.parent;
        while (row != null && row.localName != 'tr') {
          row = row.parent;
        }
        if (row != null) {
          final cells = row.querySelectorAll('td');
          if (cells.isNotEmpty) {
            quantity = int.tryParse(cells.first.text.trim()) ?? 0;
          }
        }
      }

      // Some grouped layouts put the quantity in a nearby wrapper.
      if (quantity == 0) {
        dom.Element? ancestor = link.parent;
        for (var depth = 0; ancestor != null && depth < 4; depth++) {
          final text = ancestor.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          final match = RegExp(r'^(\d+)\s+(.+)$').firstMatch(text);
          if (match != null) {
            quantity = int.tryParse(match.group(1) ?? '') ?? 0;
            if (linkText.isEmpty) name = match.group(2)?.trim() ?? '';
            break;
          }
          ancestor = ancestor.parent;
        }
      }

      if (quantity < 1 || quantity > 60 || name.isEmpty) continue;

      final number = path.last;
      final collectionId = path[path.length - 2];
      final key = '$name|$number|$collectionId';
      if (!seen.add(key)) continue;

      // O HTML da decklist contém um selo da coleção perto do link da carta.
      // Não usar esse IMG: a arte completa vem do CDN oficial do Limitless.
      // O CDN usa sempre três dígitos no número da carta (ex.: 016, 062, 095).
      final normalizedNumber = number.padLeft(3, '0');
      final imageUrl =
          'https://limitlesstcg.nyc3.cdn.digitaloceanspaces.com/tpci/'
          '${collectionId}/${collectionId}_${normalizedNumber}_R_EN.png';

      cards.add(LimitlessDeckCard(
        quantity: quantity,
        name: name,
        number: number,
        collectionId: collectionId,
        collectionName: '',
        imageUrl: imageUrl,
      ));
    }
    return cards;
  }

  @visibleForTesting
  static List<LimitlessTournament> parseTournamentList(String source) {
    final document = html_parser.parse(source);
    final results = <LimitlessTournament>[];
    final seen = <String>{};

    for (final row in document.querySelectorAll('table tr')) {
      final cells = row.querySelectorAll('td');
      if (cells.length < 4) continue;

      dom.Element? tournamentLink;
      for (final anchor in row.querySelectorAll('a[href]')) {
        final href = anchor.attributes['href'] ?? '';
        if (RegExp(r'^/tournaments/\d+/?$').hasMatch(href)) {
          tournamentLink = anchor;
          break;
        }
      }
      if (tournamentLink == null) continue;

      final href = tournamentLink.attributes['href']!;
      final id = RegExp(r'/tournaments/(\d+)').firstMatch(href)?.group(1) ?? '';
      if (id.isEmpty || !seen.add(id)) continue;

      final texts = cells.map((cell) => cell.text.trim()).toList();
      final country = row.querySelector('img[alt]')?.attributes['alt'] ?? '';
      final playerCounts = texts
          .map((value) => int.tryParse(value.replaceAll(',', '').replaceAll('.', '')))
          .whereType<int>()
          .toList();
      final format = texts.firstWhere(
        (value) => value.toLowerCase().contains('standard') ||
            value.toLowerCase().contains('expanded') ||
            value.toLowerCase().contains('gym'),
        orElse: () => '',
      );
      final winner = cells.isNotEmpty ? cells.last.text.trim() : '';

      results.add(LimitlessTournament(
        id: id,
        name: tournamentLink.text.trim(),
        date: cells.first.text.trim(),
        country: country,
        players: playerCounts.isEmpty ? null : playerCounts.last,
        winner: winner,
        format: format,
        category: _categoryFromName(tournamentLink.text.trim()),
      ));
    }
    return results;
  }

  @visibleForTesting
  static List<LimitlessStanding> parseStandings(String source) {
    final document = html_parser.parse(source);
    final results = <LimitlessStanding>[];
    final seen = <String>{};

    for (final row in document.querySelectorAll('table tr')) {
      final cells = row.querySelectorAll('td');
      if (cells.length < 3) continue;
      final placing = int.tryParse(cells.first.text.trim().replaceAll(RegExp(r'[^0-9]'), ''));
      if (placing == null) continue;

      final playerAnchor = row.querySelector('a[href*="/players/"]');
      final player = playerAnchor?.text.trim() ??
          (cells.length > 1 ? cells[1].text.trim() : '');
      if (player.isEmpty || !seen.add('$placing|$player')) continue;

      final deckAnchor = row.querySelector('a[href*="/decks/"]');
      final decklistAnchor = row.querySelector('a[href*="/decks/list/"]');
      final country = row.querySelector('img[alt]')?.attributes['alt'] ?? '';
      dom.Element? deckImage;
      dom.Element? deckNode = deckAnchor;
      for (var depth = 0; deckNode != null && depth < 5; depth++) {
        deckImage ??= deckNode.querySelector('img[data-src], img[src]');
        if (deckImage != null) break;
        deckNode = deckNode.parent;
      }
      final rawDeckImage = deckImage?.attributes['data-src'] ?? deckImage?.attributes['src'] ?? '';
      final deckImageUrl = rawDeckImage.isEmpty ? '' : Uri.parse(_baseUrl).resolve(rawDeckImage).toString();

      results.add(LimitlessStanding(
        placing: placing,
        player: player,
        country: country,
        deck: deckAnchor?.text.trim() ?? '',
        decklistUrl: decklistAnchor == null
            ? ''
            : Uri.parse(_baseUrl).resolve(
                decklistAnchor.attributes['href'] ?? '',
              ).toString(),
        deckImageUrl: deckImageUrl,
      ));
    }
    return results;
  }

  void dispose() => _client.close();
}
).firstMatch(value);
  if (match != null) {
    return DateTime(int.parse(match.group(3)!), int.parse(match.group(2)!), int.parse(match.group(1)!));
  }
  return null;
}

@immutable
class LimitlessTournament {
  final String id;
  final String name;
  final String date;
  final String country;
  final int? players;
  final String winner;
  final String format;
  final String category;

  const LimitlessTournament({
    required this.id,
    required this.name,
    required this.date,
    required this.country,
    required this.players,
    required this.winner,
    required this.format,
    this.category = 'Outros',
  });

  String get url => 'https://limitlesstcg.com/tournaments/$id';

  String get countryFlag {
    final code = country.trim().toUpperCase();
    if (!RegExp(r'^[A-Z]{2}$').hasMatch(code)) return '';
    return String.fromCharCodes(code.codeUnits.map((unit) => unit + 127397));
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'date': date,
        'country': country,
        'players': players,
        'winner': winner,
        'format': format,
        'category': category,
      };

  factory LimitlessTournament.fromJson(Map<String, dynamic> json) =>
      LimitlessTournament(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        date: json['date']?.toString() ?? '',
        country: json['country']?.toString() ?? '',
        players: int.tryParse(json['players']?.toString() ?? ''),
        winner: json['winner']?.toString() ?? '',
        format: json['format']?.toString() ?? '',
        category: json['category']?.toString() ??
            _categoryFromName(json['name']?.toString() ?? ''),
      );
}

@immutable
class LimitlessStanding {
  final int? placing;
  final String player;
  final String country;
  final String deck;
  final String decklistUrl;
  final String deckImageUrl;

  const LimitlessStanding({
    required this.placing,
    required this.player,
    required this.country,
    required this.deck,
    required this.decklistUrl,
    this.deckImageUrl = '',
  });

  Map<String, dynamic> toJson() => {
        'placing': placing,
        'player': player,
        'country': country,
        'deck': deck,
        'decklistUrl': decklistUrl,
        'deckImageUrl': deckImageUrl,
      };

  factory LimitlessStanding.fromJson(Map<String, dynamic> json) =>
      LimitlessStanding(
        placing: int.tryParse(json['placing']?.toString() ?? ''),
        player: json['player']?.toString() ?? '',
        country: json['country']?.toString() ?? '',
        deck: json['deck']?.toString() ?? '',
        decklistUrl: json['decklistUrl']?.toString() ?? '',
        deckImageUrl: json['deckImageUrl']?.toString() ?? '',
      );
}


@immutable
class LimitlessDeckCard {
  final int quantity;
  final String name;
  final String number;
  final String collectionId;
  final String collectionName;
  final String imageUrl;

  const LimitlessDeckCard({
    required this.quantity,
    required this.name,
    required this.number,
    required this.collectionId,
    required this.collectionName,
    this.imageUrl = '',
  });
}

@immutable
class LimitlessCardDeckMatch {
  final LimitlessTournament tournament;
  final LimitlessStanding standing;
  final String decklistUrl;

  const LimitlessCardDeckMatch({
    required this.tournament,
    required this.standing,
    required this.decklistUrl,
  });
}

/// Reads the public, server-rendered pages of the main Limitless TCG database.
/// It intentionally does not call play.limitlesstcg.com or its tournament API.
class LimitlessTcgService {
  LimitlessTcgService({http.Client? client}) : _client = client ?? http.Client();

  static const String _baseUrl = 'https://limitlesstcg.com';
  static const String _eventsCacheKey = 'limitless_events_cache_v2';
  static const String _eventsCacheTimeKey = 'limitless_events_cache_time_v2';
  final http.Client _client;

  Future<String> _getPage(Uri uri) async {
    final response = await _client
        .get(uri, headers: const {
          'User-Agent': 'PokemonTCGManager/1.0 (public tournament database reader)',
          'Accept': 'text/html,application/xhtml+xml',
        })
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw Exception('Limitless respondeu HTTP ${response.statusCode}.');
    }
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }

  Future<List<LimitlessTournament>> fetchTournaments({bool forceRefresh = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString(_eventsCacheKey);
    final savedAt = prefs.getInt(_eventsCacheTimeKey) ?? 0;
    final fresh = DateTime.now().millisecondsSinceEpoch - savedAt < const Duration(hours: 6).inMilliseconds;
    if (!forceRefresh && fresh && cached != null) {
      try {
        final list = (jsonDecode(cached) as List).whereType<Map>()
            .map((item) => LimitlessTournament.fromJson(Map<String, dynamic>.from(item)))
            .where((item) => item.id.isNotEmpty).toList();
        if (list.isNotEmpty) return list;
      } catch (_) {}
    }
    final types = <String>['regional', 'international', 'worlds', 'special', 'national', 'cl'];
    final merged = <String, LimitlessTournament>{};
    for (final type in types) {
      final uri = Uri.parse('$_baseUrl/tournaments').replace(queryParameters: {'time': 'all', 'type': type});
      final html = await _getPage(uri);
      for (final event in parseTournamentList(html)) { merged[event.id] = event; }
    }
    final tournaments = merged.values.toList()..sort((a, b) => b.date.compareTo(a.date));
    if (tournaments.isEmpty) throw Exception('Nenhum torneio reconhecido nas categorias do Limitless.');
    await prefs.setString(_eventsCacheKey, jsonEncode(tournaments.map((item) => item.toJson()).toList()));
    await prefs.setInt(_eventsCacheTimeKey, DateTime.now().millisecondsSinceEpoch);
    return tournaments;
  }

  Future<List<LimitlessStanding>> fetchStandings(String tournamentId) async {
    if (!RegExp(r'^\d+$').hasMatch(tournamentId)) {
      throw ArgumentError.value(tournamentId, 'tournamentId');
    }
    final cacheKey = 'limitless_standings_${tournamentId}_v1';
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString(cacheKey);
    if (cached != null) {
      try {
        final list = (jsonDecode(cached) as List)
            .whereType<Map>()
            .map((item) => LimitlessStanding.fromJson(
                  Map<String, dynamic>.from(item),
                ))
            .toList();
        if (list.isNotEmpty) return list;
      } catch (_) {
        // Ignora cache danificada.
      }
    }

    final page = await _getPage(
      Uri.parse('$_baseUrl/tournaments/$tournamentId'),
    );
    final standings = parseStandings(page);
    if (standings.isNotEmpty) {
      await prefs.setString(
        cacheKey,
        jsonEncode(standings.map((item) => item.toJson()).toList()),
      );
    }
    return standings;
  }


  Future<List<LimitlessDeckCard>> fetchDecklist(String decklistUrl) async {
    final uri = Uri.tryParse(decklistUrl);
    if (uri == null ||
        uri.host != 'limitlesstcg.com' ||
        !uri.path.startsWith('/decks/list/')) {
      throw ArgumentError.value(decklistUrl, 'decklistUrl');
    }
    final prefs = await SharedPreferences.getInstance();
    final cacheKey = 'limitless_decklist_cards_${base64Url.encode(utf8.encode(decklistUrl)).replaceAll('=', '')}';
    final cached = prefs.getString(cacheKey);
    if (cached != null) {
      try {
        final items = (jsonDecode(cached) as List).whereType<Map>();
        return items.map((item) => LimitlessDeckCard(
          quantity: int.tryParse(item['quantity']?.toString() ?? '') ?? 1,
          name: item['name']?.toString() ?? '',
          number: item['number']?.toString() ?? '',
          collectionId: item['collectionId']?.toString() ?? '',
          collectionName: item['collectionName']?.toString() ?? '',
          imageUrl: item['imageUrl']?.toString() ?? '',
        )).toList();
      } catch (_) {}
    }
    final html = await _getPage(uri);
    final parsed = parseDecklist(html);

    // Resolve a imagem pela própria página oficial de cada impressão.
    // Isso evita presumir que todo set/variante usa a mesma convenção de arquivo.
    final resolved = List<LimitlessDeckCard>.from(parsed);
    var nextIndex = 0;
    Future<void> worker() async {
      while (true) {
        final index = nextIndex++;
        if (index >= resolved.length) return;
        final card = resolved[index];
        try {
          final cardUri = Uri.parse(
            '$_baseUrl/cards/${Uri.encodeComponent(card.collectionId)}/'
            '${Uri.encodeComponent(card.number)}',
          );
          final cardHtml = await _getPage(cardUri);
          final document = html_parser.parse(cardHtml);
          // O Limitless usa mais de um provedor para imagens:
          // cartas recentes no CDN próprio e impressões antigas
          // (ex.: Supreme Victors) em images.pokemontcg.io.
          final imageAnchor = document.querySelector(
                'a[href*="limitlesstcg.nyc3.cdn.digitaloceanspaces.com/tpci/"]',
              ) ??
              document.querySelector('a[href*="images.pokemontcg.io/"]') ??
              document.querySelector(
                r'a[href$=".png"], a[href$=".jpg"], a[href$=".webp"]',
              );
          final imageElement = document.querySelector(
            'img[data-src*="limitlesstcg.nyc3.cdn.digitaloceanspaces.com"], '
            'img[src*="limitlesstcg.nyc3.cdn.digitaloceanspaces.com"], '
            'img[data-src*="images.pokemontcg.io/"], '
            'img[src*="images.pokemontcg.io/"]',
          );
          final imageHref = imageAnchor?.attributes['href'] ??
              imageElement?.attributes['data-src'] ??
              imageElement?.attributes['src'] ??
              '';
          final imageUrl = imageHref.isEmpty
              ? card.imageUrl
              : Uri.parse(_baseUrl).resolve(imageHref).toString();
          resolved[index] = LimitlessDeckCard(
            quantity: card.quantity,
            name: card.name,
            number: card.number,
            collectionId: card.collectionId,
            collectionName: card.collectionName,
            imageUrl: imageUrl,
          );
        } catch (_) {
          // Mantém a URL construída como fallback se a página individual falhar.
        }
      }
    }

    await Future.wait(List.generate(
      resolved.length < 4 ? resolved.length : 4,
      (_) => worker(),
    ));
    await prefs.setString(cacheKey, jsonEncode(resolved.map((card) => {
      'quantity': card.quantity,
      'name': card.name,
      'number': card.number,
      'collectionId': card.collectionId,
      'collectionName': card.collectionName,
      'imageUrl': card.imageUrl,
    }).toList()));
    return resolved;
  }

  Future<List<String>> _fetchCardNamesForSearch(String decklistUrl) async {
    final prefs = await SharedPreferences.getInstance();
    final key = 'limitless_search_names_${base64Url.encode(utf8.encode(decklistUrl)).replaceAll('=', '')}';
    final cached = prefs.getStringList(key);
    if (cached != null) return cached;

    // Reuse full decklists downloaded by older app versions/search attempts.
    // This migrates their card names into the lightweight search cache
    // without making another network request.
    final fullCacheKey = 'limitless_decklist_cards_${base64Url.encode(utf8.encode(decklistUrl)).replaceAll('=', '')}';
    final fullCache = prefs.getString(fullCacheKey);
    if (fullCache != null) {
      try {
        final items = (jsonDecode(fullCache) as List).whereType<Map>();
        final names = items
            .map((item) => item['name']?.toString() ?? '')
            .where((name) => name.isNotEmpty)
            .toSet()
            .toList();
        await prefs.setStringList(key, names);
        return names;
      } catch (_) {}
    }

    final uri = Uri.tryParse(decklistUrl);
    if (uri == null || uri.host != 'limitlesstcg.com' || !uri.path.startsWith('/decks/list/')) {
      throw ArgumentError.value(decklistUrl, 'decklistUrl');
    }
    final html = await _getPage(uri);
    final names = parseDecklist(html).map((card) => card.name).where((name) => name.isNotEmpty).toSet().toList();
    await prefs.setStringList(key, names);
    return names;
  }

  Future<List<LimitlessCardDeckMatch>> searchDecksByCard(
    String cardName, {
    void Function(int completed, int total)? onProgress,
  }) async {
    final query = cardName.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    if (query.isEmpty) return [];

    final tournaments = await fetchTournaments();
    final candidates = <LimitlessCardDeckMatch>[];
    final seenUrls = <String>{};

    // Load tournament standings concurrently instead of waiting for each event.
    var tournamentIndex = 0;
    Future<void> standingsWorker() async {
      while (true) {
        final index = tournamentIndex++;
        if (index >= tournaments.length) return;
        final tournament = tournaments[index];
        try {
          final standings = await fetchStandings(tournament.id);
          for (final standing in standings) {
            final url = standing.decklistUrl;
            if (url.isEmpty || !seenUrls.add(url)) continue;
            candidates.add(LimitlessCardDeckMatch(
              tournament: tournament,
              standing: standing,
              decklistUrl: url,
            ));
          }
        } catch (error) {
          debugPrint('Falha ao ler participantes do torneio ${tournament.id}: $error');
        }
      }
    }

    await Future.wait(List.generate(
      tournaments.length < 12 ? tournaments.length : 12,
      (_) => standingsWorker(),
    ));

    final matches = <LimitlessCardDeckMatch>[];
    var next = 0;
    var completed = 0;
    Future<void> deckWorker() async {
      while (true) {
        final index = next++;
        if (index >= candidates.length) return;
        final candidate = candidates[index];
        try {
          // This endpoint reads only the decklist HTML and caches card names.
          // Do not call fetchDecklist here: it resolves images by requesting
          // every individual card page, which is unnecessary for text search.
          final names = await _fetchCardNamesForSearch(candidate.decklistUrl);
          if (names.any((name) =>
              name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim().contains(query))) {
            matches.add(candidate);
          }
        } catch (error) {
          debugPrint('Falha ao pesquisar deck ${candidate.decklistUrl}: $error');
        } finally {
          completed++;
          onProgress?.call(completed, candidates.length);
        }
      }
    }

    await Future.wait(List.generate(
      candidates.length < 24 ? candidates.length : 24,
      (_) => deckWorker(),
    ));
    return matches;
  }

  @visibleForTesting
  static List<LimitlessDeckCard> parseDecklist(String source) {
    final document = html_parser.parse(source);
    final cards = <LimitlessDeckCard>[];
    final seen = <String>{};

    for (final link in document.querySelectorAll('a[href*="/cards/"]')) {
      final href = link.attributes['href'] ?? '';
      final path = Uri.tryParse(href)?.pathSegments ?? const <String>[];
      if (path.length < 3 || path[path.length - 3] != 'cards') continue;

      final linkText = link.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      var quantity = 0;
      var name = linkText;

      // Current grouped layout may include the quantity in the card link.
      final inlineMatch = RegExp(r'^(\d+)\s+(.+)$').firstMatch(linkText);
      if (inlineMatch != null) {
        quantity = int.tryParse(inlineMatch.group(1) ?? '') ?? 0;
        name = inlineMatch.group(2)?.trim() ?? '';
      }

      // Legacy public decklists keep the quantity in the first table cell.
      if (quantity == 0) {
        dom.Element? row = link.parent;
        while (row != null && row.localName != 'tr') {
          row = row.parent;
        }
        if (row != null) {
          final cells = row.querySelectorAll('td');
          if (cells.isNotEmpty) {
            quantity = int.tryParse(cells.first.text.trim()) ?? 0;
          }
        }
      }

      // Some grouped layouts put the quantity in a nearby wrapper.
      if (quantity == 0) {
        dom.Element? ancestor = link.parent;
        for (var depth = 0; ancestor != null && depth < 4; depth++) {
          final text = ancestor.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          final match = RegExp(r'^(\d+)\s+(.+)$').firstMatch(text);
          if (match != null) {
            quantity = int.tryParse(match.group(1) ?? '') ?? 0;
            if (linkText.isEmpty) name = match.group(2)?.trim() ?? '';
            break;
          }
          ancestor = ancestor.parent;
        }
      }

      if (quantity < 1 || quantity > 60 || name.isEmpty) continue;

      final number = path.last;
      final collectionId = path[path.length - 2];
      final key = '$name|$number|$collectionId';
      if (!seen.add(key)) continue;

      // O HTML da decklist contém um selo da coleção perto do link da carta.
      // Não usar esse IMG: a arte completa vem do CDN oficial do Limitless.
      // O CDN usa sempre três dígitos no número da carta (ex.: 016, 062, 095).
      final normalizedNumber = number.padLeft(3, '0');
      final imageUrl =
          'https://limitlesstcg.nyc3.cdn.digitaloceanspaces.com/tpci/'
          '${collectionId}/${collectionId}_${normalizedNumber}_R_EN.png';

      cards.add(LimitlessDeckCard(
        quantity: quantity,
        name: name,
        number: number,
        collectionId: collectionId,
        collectionName: '',
        imageUrl: imageUrl,
      ));
    }
    return cards;
  }

  @visibleForTesting
  static List<LimitlessTournament> parseTournamentList(String source) {
    final document = html_parser.parse(source);
    final results = <LimitlessTournament>[];
    final seen = <String>{};

    for (final row in document.querySelectorAll('table tr')) {
      final cells = row.querySelectorAll('td');
      if (cells.length < 4) continue;

      dom.Element? tournamentLink;
      for (final anchor in row.querySelectorAll('a[href]')) {
        final href = anchor.attributes['href'] ?? '';
        if (RegExp(r'^/tournaments/\d+/?$').hasMatch(href)) {
          tournamentLink = anchor;
          break;
        }
      }
      if (tournamentLink == null) continue;

      final href = tournamentLink.attributes['href']!;
      final id = RegExp(r'/tournaments/(\d+)').firstMatch(href)?.group(1) ?? '';
      if (id.isEmpty || !seen.add(id)) continue;

      final texts = cells.map((cell) => cell.text.trim()).toList();
      final country = row.querySelector('img[alt]')?.attributes['alt'] ?? '';
      final playerCounts = texts
          .map((value) => int.tryParse(value.replaceAll(',', '').replaceAll('.', '')))
          .whereType<int>()
          .toList();
      final format = texts.firstWhere(
        (value) => value.toLowerCase().contains('standard') ||
            value.toLowerCase().contains('expanded') ||
            value.toLowerCase().contains('gym'),
        orElse: () => '',
      );
      final winner = cells.isNotEmpty ? cells.last.text.trim() : '';

      results.add(LimitlessTournament(
        id: id,
        name: tournamentLink.text.trim(),
        date: cells.first.text.trim(),
        country: country,
        players: playerCounts.isEmpty ? null : playerCounts.last,
        winner: winner,
        format: format,
        category: _categoryFromName(tournamentLink.text.trim()),
      ));
    }
    return results;
  }

  @visibleForTesting
  static List<LimitlessStanding> parseStandings(String source) {
    final document = html_parser.parse(source);
    final results = <LimitlessStanding>[];
    final seen = <String>{};

    for (final row in document.querySelectorAll('table tr')) {
      final cells = row.querySelectorAll('td');
      if (cells.length < 3) continue;
      final placing = int.tryParse(cells.first.text.trim().replaceAll(RegExp(r'[^0-9]'), ''));
      if (placing == null) continue;

      final playerAnchor = row.querySelector('a[href*="/players/"]');
      final player = playerAnchor?.text.trim() ??
          (cells.length > 1 ? cells[1].text.trim() : '');
      if (player.isEmpty || !seen.add('$placing|$player')) continue;

      final deckAnchor = row.querySelector('a[href*="/decks/"]');
      final decklistAnchor = row.querySelector('a[href*="/decks/list/"]');
      final country = row.querySelector('img[alt]')?.attributes['alt'] ?? '';
      dom.Element? deckImage;
      dom.Element? deckNode = deckAnchor;
      for (var depth = 0; deckNode != null && depth < 5; depth++) {
        deckImage ??= deckNode.querySelector('img[data-src], img[src]');
        if (deckImage != null) break;
        deckNode = deckNode.parent;
      }
      final rawDeckImage = deckImage?.attributes['data-src'] ?? deckImage?.attributes['src'] ?? '';
      final deckImageUrl = rawDeckImage.isEmpty ? '' : Uri.parse(_baseUrl).resolve(rawDeckImage).toString();

      results.add(LimitlessStanding(
        placing: placing,
        player: player,
        country: country,
        deck: deckAnchor?.text.trim() ?? '',
        decklistUrl: decklistAnchor == null
            ? ''
            : Uri.parse(_baseUrl).resolve(
                decklistAnchor.attributes['href'] ?? '',
              ).toString(),
        deckImageUrl: deckImageUrl,
      ));
    }
    return results;
  }

  void dispose() => _client.close();
}
