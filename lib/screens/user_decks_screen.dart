import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/limitless_tcg_service.dart';

class UserSavedDeck {
  final String id;
  final String name;
  final String source;
  final String sourceUrl;
  final List<Map<String, dynamic>> cards;
  final DateTime updatedAt;

  const UserSavedDeck({
    required this.id,
    required this.name,
    required this.source,
    required this.sourceUrl,
    required this.cards,
    required this.updatedAt,
  });

  int get total => cards.fold<int>(
      0, (sum, card) => sum + (int.tryParse(card['quantity'].toString()) ?? 0));

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'source': source,
        'sourceUrl': sourceUrl,
        'cards': cards,
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory UserSavedDeck.fromJson(Map<String, dynamic> json) => UserSavedDeck(
        id: json['id']?.toString() ?? DateTime.now().microsecondsSinceEpoch.toString(),
        name: json['name']?.toString() ?? 'Deck sem nome',
        source: json['source']?.toString() ?? 'Importado',
        sourceUrl: json['sourceUrl']?.toString() ?? '',
        cards: (json['cards'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList(),
        updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? '') ??
            DateTime.now(),
      );
}

class UserDeckStore {
  static const _key = 'tcg_user_decks_v1';

  static Future<List<UserSavedDeck>> all() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.isEmpty) return [];
    try {
      return (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((e) => UserSavedDeck.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _write(List<UserSavedDeck> decks) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _key, jsonEncode(decks.map((deck) => deck.toJson()).toList()));
  }

  static Future<void> save({
    required String name,
    required String source,
    required String sourceUrl,
    required List<LimitlessDeckCard> cards,
  }) async {
    final decks = await all();
    final existing = decks.indexWhere((deck) =>
        sourceUrl.isNotEmpty && deck.sourceUrl == sourceUrl);
    final saved = UserSavedDeck(
      id: existing >= 0
          ? decks[existing].id
          : DateTime.now().microsecondsSinceEpoch.toString(),
      name: name,
      source: source,
      sourceUrl: sourceUrl,
      cards: cards.map((card) => {
        'quantity': card.quantity,
        'name': card.name,
        'number': card.number,
        'collectionId': card.collectionId,
        'collectionName': card.collectionName,
        'imageUrl': card.imageUrl,
      }).toList(),
      updatedAt: DateTime.now(),
    );
    if (existing >= 0) {
      decks[existing] = saved;
    } else {
      decks.insert(0, saved);
    }
    await _write(decks);
  }

  static Future<void> rename(String id, String name) async {
    final decks = await all();
    final index = decks.indexWhere((deck) => deck.id == id);
    if (index < 0) return;
    final old = decks[index];
    decks[index] = UserSavedDeck(
      id: old.id,
      name: name,
      source: old.source,
      sourceUrl: old.sourceUrl,
      cards: old.cards,
      updatedAt: DateTime.now(),
    );
    await _write(decks);
  }

  static Future<void> remove(String id) async {
    final decks = await all();
    decks.removeWhere((deck) => deck.id == id);
    await _write(decks);
  }

  static Future<void> importText(String name, String text) async {
    final cards = <Map<String, dynamic>>[];
    final lines = text.split(RegExp(r'[\r\n]+'));
    final pattern = RegExp(r'^\s*(\d+)\s+(.+?)\s+([A-Za-z0-9]{2,6})\s+(\d+[a-zA-Z]?)\s*$');
    for (final line in lines) {
      final value = line.trim();
      if (value.isEmpty ||
          value.startsWith('#') ||
          RegExp(r'^(Pokémon|Pokemon|Trainer|Energy|Total)\b', caseSensitive: false).hasMatch(value)) {
        continue;
      }
      final match = pattern.firstMatch(value);
      if (match == null) continue;
      cards.add({
        'quantity': int.tryParse(match.group(1)!) ?? 1,
        'name': match.group(2)!.trim(),
        'collectionId': match.group(3)!.toUpperCase(),
        'number': match.group(4)!,
        'collectionName': '',
        'imageUrl': '',
      });
    }
    if (cards.isEmpty) {
      throw const FormatException(
          'Nenhuma carta reconhecida. Use linhas no formato: 4 Dreepy TWM 128.');
    }
    final decks = await all();
    decks.insert(0, UserSavedDeck(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: name,
      source: 'Importado por texto',
      sourceUrl: '',
      cards: cards,
      updatedAt: DateTime.now(),
    ));
    await _write(decks);
  }

  static String exportText(UserSavedDeck deck) => deck.cards.map((card) =>
      '${card['quantity']} ${card['name']} ${card['collectionId']} ${card['number']}').join('\n');
}

class UserDecksScreen extends StatefulWidget {
  const UserDecksScreen({super.key});

  @override
  State<UserDecksScreen> createState() => _UserDecksScreenState();
}

class _UserDecksScreenState extends State<UserDecksScreen> {
  List<UserSavedDeck> _decks = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final decks = await UserDeckStore.all();
    if (!mounted) return;
    setState(() {
      _decks = decks;
      _loading = false;
    });
  }

  Future<void> _importDeck() async {
    final name = TextEditingController(text: 'Meu deck');
    final text = TextEditingController();
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Colar deck'),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: name, decoration: const InputDecoration(labelText: 'Nome do deck')),
              const SizedBox(height: 12),
              TextField(
                controller: text,
                minLines: 8,
                maxLines: 12,
                decoration: const InputDecoration(
                  labelText: 'Lista de cartas',
                  hintText: '4 Dreepy TWM 128\n4 Drakloak TWM 129',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Importar')),
        ],
      ),
    );
    if (accepted != true) return;
    try {
      await UserDeckStore.importText(
        name.text.trim().isEmpty ? 'Deck importado' : name.text.trim(),
        text.text,
      );
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Deck importado para Decks do usuário.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.toString().replaceFirst('FormatException: ', ''))),
        );
      }
    }
  }

  Future<void> _rename(UserSavedDeck deck) async {
    final controller = TextEditingController(text: deck.name);
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Renomear deck'),
        content: TextField(controller: controller, autofocus: true, decoration: const InputDecoration(labelText: 'Nome')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, controller.text.trim()), child: const Text('Salvar')),
        ],
      ),
    );
    if (value == null || value.isEmpty) return;
    await UserDeckStore.rename(deck.id, value);
    await _load();
  }

  Future<void> _copy(UserSavedDeck deck) async {
    await Clipboard.setData(ClipboardData(text: UserDeckStore.exportText(deck)));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Deck copiado para a área de transferência.')),
    );
  }

  Future<void> _remove(UserSavedDeck deck) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remover deck?'),
        content: Text('"${deck.name}" será removido de Decks do usuário.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Remover')),
        ],
      ),
    );
    if (accepted == true) {
      await UserDeckStore.remove(deck.id);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Decks do usuário'),
      actions: [
        IconButton(
          tooltip: 'Colar deck',
          onPressed: _importDeck,
          icon: const Icon(Icons.content_paste),
        ),
      ],
    ),
    body: _loading
        ? const Center(child: CircularProgressIndicator())
        : _decks.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.collections_bookmark_outlined, size: 52),
                      const SizedBox(height: 12),
                      const Text('Seus decks favoritos e importados aparecerão aqui.', textAlign: TextAlign.center),
                      const SizedBox(height: 12),
                      FilledButton.icon(onPressed: _importDeck, icon: const Icon(Icons.content_paste), label: const Text('Colar deck')),
                    ],
                  ),
                ),
              )
            : ListView.separated(
                padding: const EdgeInsets.all(12),
                itemCount: _decks.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final deck = _decks[index];
                  final firstImage = deck.cards
                      .map((card) => card['imageUrl']?.toString() ?? '')
                      .firstWhere((url) => url.isNotEmpty, orElse: () => '');
                  return Card(
                    child: ListTile(
                      leading: SizedBox(
                        width: 48,
                        height: 64,
                        child: firstImage.isEmpty
                            ? const Icon(Icons.style_outlined, size: 32)
                            : Image.network(firstImage, fit: BoxFit.contain,
                                errorBuilder: (_, __, ___) => const Icon(Icons.style_outlined)),
                      ),
                      title: Text(deck.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text('${deck.cards.length} cartas diferentes • ${deck.total} cartas\n${deck.source}'),
                      isThreeLine: true,
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => UserDeckDetailScreen(deck: deck)),
                      ).then((_) => _load()),
                      trailing: PopupMenuButton<String>(
                        onSelected: (value) {
                          if (value == 'rename') _rename(deck);
                          if (value == 'copy') _copy(deck);
                          if (value == 'remove') _remove(deck);
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'rename', child: Text('Renomear')),
                          PopupMenuItem(value: 'copy', child: Text('Copiar lista')),
                          PopupMenuItem(value: 'remove', child: Text('Remover')),
                        ],
                      ),
                    ),
                  );
                },
              ),
  );
}

class UserDeckDetailScreen extends StatelessWidget {
  final UserSavedDeck deck;
  const UserDeckDetailScreen({super.key, required this.deck});

  void _showGallery(BuildContext context, List<Map<String, dynamic>> cards, int initialIndex) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        insetPadding: const EdgeInsets.all(12),
        child: SizedBox(
          height: MediaQuery.of(dialogContext).size.height * 0.78,
          child: PageView.builder(
            controller: PageController(initialPage: initialIndex),
            itemCount: cards.length,
            itemBuilder: (context, index) {
              final url = cards[index]['imageUrl']?.toString() ?? '';
              return InteractiveViewer(
                minScale: 0.8, maxScale: 5,
                child: Center(
                  child: url.isEmpty
                      ? const Icon(Icons.image_not_supported_outlined, size: 64)
                      : Image.network(url, fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined, size: 64)),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cards = deck.cards;
    final total = deck.total;
    return Scaffold(
      appBar: AppBar(
        title: Text(deck.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: 'Copiar deck',
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: UserDeckStore.exportText(deck)));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Deck copiado para a área de transferência.')),
                );
              }
            },
            icon: const Icon(Icons.copy),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(child: Text('${cards.length} cartas diferentes', style: Theme.of(context).textTheme.titleMedium)),
                Text('$total cartas'),
              ],
            ),
          ),
          Expanded(
            child: GridView.builder(
              padding: const EdgeInsets.all(1),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                childAspectRatio: 0.70,
                crossAxisSpacing: 1,
                mainAxisSpacing: 1,
              ),
              itemCount: cards.length,
              itemBuilder: (context, index) {
                final card = cards[index];
                final image = card['imageUrl']?.toString() ?? '';
                return Card(
                  margin: EdgeInsets.zero,
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => _showGallery(context, cards, index),
                    child: Stack(
                    fit: StackFit.expand,
                    children: [
                      image.isEmpty
                          ? Container(
                              color: Theme.of(context).colorScheme.surfaceVariant,
                              child: const Icon(Icons.image_not_supported_outlined, size: 36),
                            )
                          : Image.network(
                              image,
                              fit: BoxFit.fill,
                              errorBuilder: (_, __, ___) => const Center(
                                child: Icon(Icons.broken_image_outlined),
                              ),
                            ),
                      Positioned(
                        right: 4,
                        bottom: 4,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Colors.black.withOpacity(0.78),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                            child: Text(
                              '${card['quantity']}x',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
