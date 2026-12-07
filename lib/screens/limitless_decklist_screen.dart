import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/limitless_tcg_service.dart';
import 'user_decks_screen.dart';

class LimitlessDecklistScreen extends StatefulWidget {
  final String title;
  final String decklistUrl;

  const LimitlessDecklistScreen({
    super.key,
    required this.title,
    required this.decklistUrl,
  });

  @override
  State<LimitlessDecklistScreen> createState() =>
      _LimitlessDecklistScreenState();
}

class _LimitlessDecklistScreenState extends State<LimitlessDecklistScreen> {
  final LimitlessTcgService _service = LimitlessTcgService();
  List<LimitlessDeckCard> _cards = const [];
  bool _loading = true;
  String _error = '';
  bool _isFavorite = false;
  bool _savingFavorite = false;

  int get _total =>
      _cards.fold(0, (sum, card) => sum + card.quantity);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _service.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final cards = await _service.fetchDecklist(widget.decklistUrl);
      if (!mounted) return;
      final saved = await UserDeckStore.all();
      if (!mounted) return;
      setState(() {
        _cards = cards;
        _isFavorite = saved.any((deck) => deck.sourceUrl == widget.decklistUrl);
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  Future<void> _copyDeck() async {
    final buffer = StringBuffer();
    for (final card in _cards) {
      buffer.writeln('${card.quantity} ${card.name} ${card.collectionId} ${card.number}');
    }
    await Clipboard.setData(ClipboardData(text: buffer.toString().trim()));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Deck copiado para a área de transferência.')),
    );
  }

  Future<void> _toggleFavorite() async {
    if (_savingFavorite || _cards.isEmpty) return;
    setState(() => _savingFavorite = true);
    try {
      if (_isFavorite) {
        final saved = await UserDeckStore.all();
        final existing = saved.where((deck) => deck.sourceUrl == widget.decklistUrl).toList();
        for (final deck in existing) { await UserDeckStore.remove(deck.id); }
      } else {
        await UserDeckStore.save(name: widget.title, source: 'Favorito do Limitless', sourceUrl: widget.decklistUrl, cards: _cards);
      }
      if (!mounted) return;
      setState(() { _isFavorite = !_isFavorite; _savingFavorite = false; });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_isFavorite ? 'Deck adicionado a Decks do usuário.' : 'Deck removido dos favoritos.')));
    } catch (error) {
      if (mounted) setState(() => _savingFavorite = false);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Não foi possível salvar: $error')));
    }
  }

  void _showImage(int initialIndex) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        insetPadding: const EdgeInsets.all(12),
        child: SizedBox(
          height: MediaQuery.of(dialogContext).size.height * 0.78,
          child: PageView.builder(
            controller: PageController(initialPage: initialIndex),
            itemCount: _cards.length,
            itemBuilder: (context, index) {
              final url = _cards[index].imageUrl;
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
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(tooltip: _isFavorite ? 'Remover dos favoritos' : 'Favoritar deck', onPressed: _loading || _savingFavorite || _cards.isEmpty ? null : _toggleFavorite, icon: _savingFavorite ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : Icon(_isFavorite ? Icons.favorite : Icons.favorite_border)),
          IconButton(tooltip: 'Decks do usuário', onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const UserDecksScreen())), icon: const Icon(Icons.collections_bookmark_outlined)),
          IconButton(
            tooltip: 'Copiar deck',
            onPressed: _cards.isEmpty ? null : _copyDeck,
            icon: const Icon(Icons.copy),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error.isNotEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'Não foi possível carregar a decklist.\n$_error',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : _cards.isEmpty
                  ? const Center(
                      child: Text(
                        'A decklist não está disponível publicamente.',
                      ),
                    )
                  : GridView.builder(
                      padding: const EdgeInsets.all(1),
                      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 3,
                        childAspectRatio: 0.70,
                        crossAxisSpacing: 3,
                        mainAxisSpacing: 3,
                      ),
                      itemCount: _cards.length,
                      itemBuilder: (context, index) {
                        final deckCard = _cards[index];
                        return Card(
                          margin: EdgeInsets.zero,
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: deckCard.imageUrl.isEmpty
                                ? null
                                : () => _showImage(index),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                deckCard.imageUrl.isEmpty
                                    ? const Center(
                                        child: Icon(Icons.image_not_supported_outlined, size: 30),
                                      )
                                    : Image.network(
                                        deckCard.imageUrl,
                                        fit: BoxFit.fill,
                                        errorBuilder: (_, __, ___) => const Center(
                                          child: Icon(Icons.broken_image_outlined, size: 26),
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
                                        '${deckCard.quantity}x',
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
    );
  }
}
