import 'package:flutter/material.dart';

import '../services/limitless_tcg_service.dart';
import 'limitless_decklist_screen.dart';

class LimitlessCardDeckSearchScreen extends StatefulWidget {
  const LimitlessCardDeckSearchScreen({super.key});

  @override
  State<LimitlessCardDeckSearchScreen> createState() => _LimitlessCardDeckSearchScreenState();
}

class _LimitlessCardDeckSearchScreenState extends State<LimitlessCardDeckSearchScreen> {
  final _service = LimitlessTcgService();
  final _controller = TextEditingController();
  List<LimitlessCardDeckMatch> _matches = [];
  bool _searching = false;
  String _error = '';
  int _completed = 0;
  int _total = 0;

  DateTime _date(String value) {
    final iso = DateTime.tryParse(value.trim());
    if (iso != null) return iso;
    const months = {'jan':1,'feb':2,'mar':3,'apr':4,'may':5,'jun':6,'jul':7,'aug':8,'sep':9,'oct':10,'nov':11,'dec':12};
    final m = RegExp(r'(\\d{1,2})\\s+([A-Za-z]+)\\s+(\\d{2,4})').firstMatch(value);
    if (m == null) return DateTime(1900);
    final month = months[m.group(2)!.toLowerCase().substring(0,3)];
    var year = int.tryParse(m.group(3)!) ?? 1900;
    if (year < 100) year += year >= 80 ? 1900 : 2000;
    return month == null ? DateTime(1900) : DateTime(year, month, int.parse(m.group(1)!));
  }

  Future<void> _search() async {
    final query = _controller.text.trim();
    if (query.isEmpty || _searching) return;
    setState(() {
      _searching = true;
      _error = '';
      _matches = [];
      _completed = 0;
      _total = 0;
    });
    try {
      final result = await _service.searchDecksByCard(query, onProgress: (done, total) {
        if (mounted) setState(() { _completed = done; _total = total; });
      });
      result.sort((a,b) => _date(b.tournament.date).compareTo(_date(a.tournament.date)));
      if (mounted) setState(() => _matches = result);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _service.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Buscar carta em decks')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            controller: _controller,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _search(),
            decoration: InputDecoration(
              labelText: 'Nome da carta',
              hintText: 'Ex.: Munkidori',
              prefixIcon: const Icon(Icons.search),
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: 'Pesquisar',
                onPressed: _searching ? null : _search,
                icon: const Icon(Icons.arrow_forward),
              ),
            ),
          ),
        ),
        if (_searching) ...[
          const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(_total == 0
                ? 'Consultando torneios e participantes…'
                : 'Analisando decklists: $_completed de $_total'),
          ),
        ],
        if (_error.isNotEmpty)
          Padding(padding: const EdgeInsets.all(12), child: Text('Erro na pesquisa: $_error')),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Row(children: [
            Expanded(child: Text('Decks encontrados', style: Theme.of(context).textTheme.titleMedium)),
            Text('${_matches.length}'),
          ]),
        ),
        Expanded(
          child: _matches.isEmpty
              ? Center(child: Text(_searching
                  ? 'A pesquisa pode levar alguns minutos na primeira execução.'
                  : 'Pesquise uma carta para encontrar todos os decks que a utilizam.'))
              : ListView.separated(
                  itemCount: _matches.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final match = _matches[index];
                    final standing = match.standing;
                    final event = match.tournament;
                    return ListTile(
                      leading: CircleAvatar(
                        child: Text(event.countryFlag.isEmpty ? 'TCG' : event.countryFlag,
                            style: const TextStyle(fontSize: 21)),
                      ),
                      title: Text(standing.player, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text([
                        event.name,
                        event.date,
                        if (event.country.isNotEmpty) event.country.toUpperCase(),
                        if (standing.deck.isNotEmpty) standing.deck,
                      ].join(' • '), maxLines: 3, overflow: TextOverflow.ellipsis),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.push(context, MaterialPageRoute(
                        builder: (_) => LimitlessDecklistScreen(
                          title: '${standing.player} • ${standing.deck}',
                          decklistUrl: match.decklistUrl,
                        ),
                      )),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}
