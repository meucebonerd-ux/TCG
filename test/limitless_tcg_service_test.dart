import 'package:flutter_test/flutter_test.dart';
import 'package:pokemon_tcg_app/services/limitless_tcg_service.dart';

void main() {
  group('LimitlessTcgService date parsing', () {
    test('accepts Limitless dates with two-digit years', () {
      expect(
        LimitlessTcgService.parseTournamentDate('31 Oct 26'),
        DateTime(2026, 10, 31),
      );
      expect(
        LimitlessTcgService.parseTournamentDate('Oct 31, 26'),
        DateTime(2026, 10, 31),
      );
      expect(
        LimitlessTcgService.parseTournamentDate('31/10/2026'),
        DateTime(2026, 10, 31),
      );
    });
  });

  group('LimitlessTcgService HTML parsing', () {
    test('extracts tournament metadata from the main database table', () {
      const html = '''
        <html><body>
          <table>
            <tr>
              <th>Date</th><th>Country</th><th>Name</th>
              <th>Format</th><th>Players</th><th>Winner</th>
            </tr>
            <tr>
              <td>31 Oct 26</td>
              <td><img alt="PL" src="/flag.png"></td>
              <td><a href="/tournaments/584">Regional Gdańsk</a></td>
              <td>standard</td><td>1739</td><td>Aarni Karjala</td>
            </tr>
          </table>
        </body></html>
      ''';

      final events = LimitlessTcgService.parseTournamentList(html);

      expect(events, hasLength(1));
      expect(events.single.id, '584');
      expect(events.single.name, 'Regional Gdańsk');
      expect(events.single.date, '31 Oct 26');
      expect(events.single.country, 'PL');
      expect(events.single.players, 1739);
      expect(events.single.winner, 'Aarni Karjala');
      expect(events.single.format, 'standard');
    });

    test('extracts player placements from a tournament results table', () {
      const html = '''
        <html><body>
          <table>
            <tr><th>Place</th><th>Player</th><th>Country</th><th>Deck</th></tr>
            <tr>
              <td>1</td>
              <td><a href="/players/5163">Aarni Karjala</a></td>
              <td><img alt="FI" src="/flag.png"></td>
              <td><a href="/decks/322">Slowking</a></td>
            </tr>
          </table>
        </body></html>
      ''';

      final standings = LimitlessTcgService.parseStandings(html);

      expect(standings, hasLength(1));
      expect(standings.single.placing, 1);
      expect(standings.single.player, 'Aarni Karjala');
      expect(standings.single.country, 'FI');
      expect(standings.single.deck, 'Slowking');
    });

    test('extracts cards from the current grouped Limitless decklist layout', () {
      const html = '''
        <html><body>
          <section>
            <h2>Pokémon (17)</h2>
            <div class="decklist-card">
              <a href="/cards/sv9/105">4 N's Zorua</a>
            </div>
            <div class="decklist-card">
              <a href="/cards/sv9/104">2 Munkidori</a>
            </div>
          </section>
          <section>
            <h2>Trainer (35)</h2>
            <div><a href="/cards/sv8/180">3 Boss's Orders</a></div>
          </section>
        </body></html>
      ''';

      final cards = LimitlessTcgService.parseDecklist(html);

      expect(cards, hasLength(3));
      expect(cards[0].quantity, 4);
      expect(cards[0].name, "N's Zorua");
      expect(cards[0].number, '105');
      expect(cards[0].collectionId, 'sv9');
      expect(cards[2].quantity, 3);
      expect(cards[2].name, "Boss's Orders");
    });

    test('extracts card quantities and identifiers from a public decklist', () {
      const html = '''
        <html><body><table>
          <tr><td>4</td><td><a href="/cards/sv3/125">Pidgeot ex</a></td></tr>
          <tr><td>2</td><td><a href="/cards/sv3/126">Pidgeotto</a></td></tr>
        </table></body></html>
      ''';

      final cards = LimitlessTcgService.parseDecklist(html);

      expect(cards, hasLength(2));
      expect(cards.first.quantity, 4);
      expect(cards.first.name, 'Pidgeot ex');
      expect(cards.first.number, '125');
      expect(cards.first.collectionId, 'sv3');
    });
  });
}
