import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:file_picker/file_picker.dart';
import 'services/collection_import_service.dart';
import 'screens/limitless_tournaments_screen.dart';

const String raizColecoes = '/sdcard/meuapp/tcg físico';
const Set<String> extensoesImagem = {'.jpg', '.jpeg', '.png', '.webp', '.gif'};

bool _colecaoDedicadaEnergia(String nome) {
  final normalizado = nome.toLowerCase().replaceAll(RegExp(r'[^a-z0-9áéíóúãõâêîôûç]+'), ' ').trim();
  return RegExp(r'(^| )(energy|energies|energia|energias)( |$)').hasMatch(normalizado);
}

Map<String, Map<String, dynamic>> _decodificarIndiceCartas(List<String> fontes) {
  final resultado = <String, Map<String, dynamic>>{};
  for (final conteudo in fontes) {
    try {
      final json = jsonDecode(conteudo);
      if (json is! Map || json['cards'] is! List) continue;
      for (final item in json['cards']) {
        if (item is! Map) continue;
        final dados = Map<String, dynamic>.from(item);
        final id = dados['collectionId']?.toString();
        final arquivo = (dados['file'] ?? (dados['files'] is List && (dados['files'] as List).isNotEmpty ? (dados['files'] as List).first : '')).toString();
        final slug = (dados['slug'] ?? '').toString().trim();
        final nome = (dados['name'] ?? '').toString().trim();
        final identificador = slug.isNotEmpty ? slug : (arquivo.isNotEmpty ? arquivo : nome);
        if (id == null || id.isEmpty || identificador.isEmpty) continue;
        final chave = '$id|${identificador.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim()}';
        resultado.putIfAbsent(chave, () => dados);
      }
    } catch (_) {}
  }
  return resultado;
}

final ValueNotifier<bool> modoEscuroGlobal = ValueNotifier<bool>(false);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final preferencias = await SharedPreferences.getInstance();
  modoEscuroGlobal.value = preferencias.getBool('modo_escuro') ?? true;
  runApp(const PokemonTcgApp());
}

class PokemonTcgApp extends StatelessWidget {
  const PokemonTcgApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: modoEscuroGlobal,
      builder: (context, escuro, _) => MaterialApp(
        title: 'Pokemon TCG Manager',
        themeMode: escuro ? ThemeMode.dark : ThemeMode.light,
        theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue), useMaterial3: true),
        darkTheme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue, brightness: Brightness.dark),
          useMaterial3: true,
        ),
        home: const ColecoesScreen(),
      ),
    );
  }
}

dynamic _decodificarJsonString(String raw) => jsonDecode(raw);

class Carta {
  final String nome;
  final File arquivo;
  final Map<String, dynamic>? dados;
  final String collectionName;
  final String collectionId;

  const Carta({required this.nome, required this.arquivo, this.dados, this.collectionName = '', this.collectionId = ''});
}

class Colecao {
  final String nome;
  final Directory pasta;
  final List<Carta> cartas;
  final File? logo;
  final String? logoAsset;
  final String? ano;
  final int totalCartas;

  const Colecao({required this.nome, required this.pasta, required this.cartas, this.logo, this.logoAsset, this.ano, this.totalCartas = 0});
}

class ColecoesScreen extends StatefulWidget {
  const ColecoesScreen({super.key});

  @override
  State<ColecoesScreen> createState() => _ColecoesScreenState();
}

class _ColecoesScreenState extends State<ColecoesScreen> {
  List<Colecao> colecoes = [];
  bool _japanMode = false;
  bool get _bibliotecaJapan => _japanMode;
  String? _modoCartasBuscaGlobalCache;
  final Map<String, DateTime?> _datasJapanPorId = {};
  Colecao? colecaoSelecionada;
  bool carregando = true;
  bool carregandoColecao = false;
  String erroMsg = '';
  String filtroTipo = 'Todos';
  String filtroRaridade = 'Todas';
  String filtroCategoria = 'Todas';
  final ScrollController _catalogoScrollController = ScrollController();
  double _catalogoScrollOffset = 0;


  Widget _imagemLogo(Colecao item) {
    const fallback = Icon(Icons.collections_outlined, size: 42);
    if (item.logo != null) {
      if (item.logo!.path.toLowerCase().endsWith('.svg')) {
        return SvgPicture.file(item.logo!, fit: BoxFit.contain);
      }
      return Image.file(item.logo!, fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => fallback);
    }
    final asset = item.logoAsset;
    if (asset == null || asset.isEmpty) return fallback;
    if (asset.toLowerCase().endsWith('.svg')) {
      return SvgPicture.asset(asset, fit: BoxFit.contain);
    }
    return Image.asset(asset, fit: BoxFit.contain,
      errorBuilder: (_, __, ___) => fallback);
  }

  void _restaurarPosicaoCatalogo() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_catalogoScrollController.hasClients) return;
      final limite = _catalogoScrollController.position.maxScrollExtent;
      _catalogoScrollController.jumpTo(_catalogoScrollOffset.clamp(0.0, limite).toDouble());
    });
  }

  @override
  void initState() {
    super.initState();
    carregarColecoes();
  }

  @override
  void dispose() {
    _catalogoScrollController.dispose();
    super.dispose();
  }

  Future<bool> garantirPermissao() async {
    if (!Platform.isAndroid) return true;

    var status = await Permission.manageExternalStorage.status;
    if (status.isGranted) return true;

    status = await Permission.manageExternalStorage.request();
    if (status.isGranted) return true;

    if (mounted) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Permissão de arquivos necessária'),
          content: const Text(
            'Para listar as coleções e abrir as imagens, permita que o '
            'Pokemon TCG Manager gerencie todos os arquivos nas configurações '
            'do Android. Depois volte ao aplicativo e atualize a tela.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancelar'),
            ),
            TextButton(
              onPressed: () async {
                Navigator.pop(context);
                await openAppSettings();
              },
              child: const Text('Abrir configurações'),
            ),
          ],
        ),
      );
    }
    return false;
  }

  Map<String, Map<String, dynamic>>? _indiceCartasCache;
  final Map<String, List<Carta>> _cartasPorColecao = {};
  List<Carta>? _cartasBuscaGlobalCache;

  DateTime? _parseDataLancamento(String raw) {
    final direto = DateTime.tryParse(raw.trim());
    if (direto != null) return direto;
    final match = RegExp(r'^(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\s+(\d{1,2}),?\s+(\d{4})$', caseSensitive: false).firstMatch(raw.trim());
    if (match == null) return null;
    const meses = {'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6, 'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12};
    final mes = meses[match.group(1)!.substring(0, 3).toLowerCase()];
    final dia = int.tryParse(match.group(2)!);
    final ano = int.tryParse(match.group(3)!);
    if (mes == null || dia == null || ano == null) return null;
    return DateTime(ano, mes, dia);
  }

  Future<void> _trocarBiblioteca(String biblioteca) async {
    final japan = biblioteca == 'Japan';
    if (_japanMode == japan) return;
    setState(() {
      _japanMode = japan;
      colecaoSelecionada = null;
      filtroTipo = 'Todos';
      filtroRaridade = 'Todas';
      filtroCategoria = 'Todas';
      colecoes = [];
      carregando = true;
      erroMsg = '';
      _indiceCartasCache = null;
      _cartasPorColecao.clear();
      _cartasBuscaGlobalCache = null;
      _modoCartasBuscaGlobalCache = null;
      _preparacaoBuscaGlobal = null;
    });
    await carregarColecoes();
  }

  Future<void> _carregarColecoesJapan() async {
    final raiz = Directory('/storage/emulated/0/meuapp/tcg jp');
    if (!await raiz.exists()) throw Exception('Pasta japonesa não encontrada: ${raiz.path}');
    final pastaLogos = Directory('/storage/emulated/0/meuapp/logos jp');
    final nomeLogoPorId = <String, String>{};
    final arquivoLogoPorNome = <String, File>{};

    // Catálogo e logos são lidos uma única vez, sem percorrer imagens das cartas.
    if (await pastaLogos.exists()) {
      final catalogo = File('${pastaLogos.path}/catalogo.json');
      if (await catalogo.exists()) {
        try {
          final raw = jsonDecode(await catalogo.readAsString());
          final registros = raw is List ? raw :
              (raw is Map && raw['collections'] is List ? raw['collections'] : const <dynamic>[]);
          for (final item in registros) {
            if (item is! Map) continue;
            final id = (item['id'] ?? item['collectionId'] ?? '').toString().trim();
            final arquivo = (item['arquivo'] ?? item['file'] ?? item['filename'] ?? item['logo'] ?? '').toString().trim();
            if (id.isNotEmpty && arquivo.isNotEmpty && arquivo != 'null') {
              nomeLogoPorId[id] = arquivo.replaceAll('\\', '/').split('/').last;
            }
          }
        } catch (e) { debugPrint('Catálogo de logos JP inválido: $e'); }
      }
      await for (final entity in pastaLogos.list(followLinks: false)) {
        if (entity is! File) continue;
        final nome = entity.uri.pathSegments.last;
        final ext = nome.contains('.') ? nome.substring(nome.lastIndexOf('.')).toLowerCase() : '';
        if (!extensoesImagem.contains(ext)) continue;
        arquivoLogoPorNome[nome.toLowerCase()] = entity;
        final match = RegExp(r'^(\d+)(?:[_-]|\.)').firstMatch(nome);
        if (match != null) nomeLogoPorId.putIfAbsent(match.group(1)!, () => nome);
      }
    }

    final pastas = <Directory>[];
    await for (final entity in raiz.list(followLinks: false)) {
      if (entity is Directory) pastas.add(entity);
    }

    // Lê os pequenos colecao.json em lotes paralelos. Não abre cartas.json
    // nem faz varredura recursiva de imagens ao montar a grade inicial.
    final resultado = <Colecao>[];
    _datasJapanPorId.clear();
    for (var inicio = 0; inicio < pastas.length; inicio += 16) {
      final lote = pastas.skip(inicio).take(16).toList();
      final encontrados = await Future.wait(lote.map((entity) async {
        final metadataFile = File('${entity.path}/colecao.json');
        final cardsFile = File('${entity.path}/cartas.json');
        if (!await metadataFile.exists() || !await cardsFile.exists()) return null;
        try {
          final raw = jsonDecode(await metadataFile.readAsString());
          if (raw is! Map) return null;
          final metadata = Map<String, dynamic>.from(raw);
          final language = (metadata['language'] ?? '').toString().trim().toLowerCase();
          if (language != 'japanese' && language != 'jp') return null;
          final id = (metadata['id'] ?? '').toString().trim();
          final name = (metadata['name'] ?? '').toString().trim();
          if (id.isEmpty || name.isEmpty) return null;
          final releaseDate = _parseDataLancamento((metadata['releaseDate'] ?? '').toString());
          final total = int.tryParse((metadata['expectedCards'] ?? '').toString()) ??
              int.tryParse((metadata['total'] ?? '').toString()) ?? 0;
          File? logo;
          final nomeLogo = nomeLogoPorId[id];
          if (nomeLogo != null) logo = arquivoLogoPorNome[nomeLogo.toLowerCase()];
          if (logo == null) {
            for (final filename in const ['logo.png', 'logo.webp', 'logo.jpg', 'symbol.png']) {
              final candidate = File('${entity.path}/$filename');
              if (await candidate.exists()) { logo = candidate; break; }
            }
          }
          _datasJapanPorId[id] = releaseDate;
          return Colecao(
            nome: id + '_' + name.replaceAll(RegExp(r'\s+'), '_'),
            pasta: entity, cartas: const <Carta>[], logo: logo,
            ano: releaseDate?.year.toString(), totalCartas: total,
          );
        } catch (e) {
          debugPrint('Metadados JP ignorados em ${entity.path}: $e');
          return null;
        }
      }));
      resultado.addAll(encontrados.whereType<Colecao>());
    }

    resultado.sort((a, b) {
      final energiaA = _colecaoDedicadaEnergia(a.nome);
      final energiaB = _colecaoDedicadaEnergia(b.nome);
      if (energiaA != energiaB) return energiaA ? 1 : -1;
      final da = _datasJapanPorId[a.nome.split('_').first];
      final db = _datasJapanPorId[b.nome.split('_').first];
      if (da != null && db != null) return db.compareTo(da);
      if (da != null) return -1;
      if (db != null) return 1;
      return a.nome.toLowerCase().compareTo(b.nome.toLowerCase());
    });
    _cartasPorColecao.clear();
    _cartasBuscaGlobalCache = null;
    _modoCartasBuscaGlobalCache = 'jp';
    _preparacaoBuscaGlobal = null;
    if (!mounted) return;
    setState(() { colecoes = resultado; colecaoSelecionada = null; carregando = false; });
  }

  Future<List<Carta>> _carregarCartasJapan(Colecao colecao) async {
    final id = colecao.nome.split('_').first;
    final metadataFile = File('${colecao.pasta.path}/colecao.json');
    final cardsFile = File('${colecao.pasta.path}/cartas.json');
    if (!await metadataFile.exists() || !await cardsFile.exists()) {
      throw FormatException('Coleção japonesa incompleta: ${colecao.nome}');
    }
    final metadataRaw = jsonDecode(await metadataFile.readAsString());
    final payloadRaw = await compute(_decodificarJsonString, await cardsFile.readAsString());
    if (metadataRaw is! Map || payloadRaw is! Map || payloadRaw['cards'] is! List) {
      throw FormatException('Formato inválido nos arquivos da coleção japonesa ${colecao.nome}');
    }
    final metadata = Map<String, dynamic>.from(metadataRaw);
    final language = (metadata['language'] ?? '').toString().trim().toLowerCase();
    if ((language != 'japanese' && language != 'jp') || metadata['id']?.toString() != id) {
      throw FormatException('Identificação/idioma não corresponde à biblioteca Japan: ${colecao.nome}');
    }
    final collectionInfo = payloadRaw['collection'];
    if (collectionInfo is Map && collectionInfo['id'] != null && collectionInfo['id'].toString() != id) {
      throw FormatException('O ID de cartas.json não corresponde ao ID de colecao.json em ${colecao.nome}');
    }
    final collectionName = (metadata['name'] ?? colecao.nome).toString();

    // Indexa as imagens locais uma única vez. Coleções JP antigas não possuem
    // image.file no JSON: nelas, o arquivo é identificado pelo ID da carta.
    final arquivosImagem = <String, File>{};
    await for (final entity in colecao.pasta.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final nome = entity.uri.pathSegments.last.toLowerCase();
      if (extensoesImagem.any((ext) => nome.endsWith(ext))) {
        arquivosImagem.putIfAbsent(nome, () => entity);
      }
    }

    final cartas = <Carta>[];
    for (final item in payloadRaw['cards'] as List) {
      if (item is! Map) continue;
      final dados = Map<String, dynamic>.from(item);
      final image = dados['image'];
      final imageRaw = image is Map ? (image['file'] ?? '').toString().trim() : '';
      final imagePath = imageRaw.replaceAll('\\', '/');
      final cardId = (dados['id'] ?? '').toString().trim();
      var imageName = imagePath.isNotEmpty ? imagePath.split('/').last : cardId;
      File? imagem;

      if (imagePath.isNotEmpty) {
        final candidates = <File>[
          File(imagePath.startsWith('/') ? imagePath : '${colecao.pasta.path}/$imagePath'),
          File('${colecao.pasta.path}/$imageName'),
          File('${colecao.pasta.path}/images/$imageName'),
          File('${colecao.pasta.path}/imagens/$imageName'),
        ];
        for (final candidate in candidates) {
          if (await candidate.exists()) {
            imagem = candidate;
            break;
          }
        }
      }
      imagem ??= arquivosImagem[imageName.toLowerCase()];

      // Formato legado: <ID>.jpg/.jpeg/.png/.webp, sem image.file no JSON.
      if (imagem == null && cardId.isNotEmpty) {
        for (final ext in extensoesImagem) {
          final encontrada = arquivosImagem['$cardId$ext'.toLowerCase()];
          if (encontrada != null) {
            imagem = encontrada;
            imageName = encontrada.uri.pathSegments.last;
            break;
          }
        }
      }
      if (imagem != null) imageName = imagem.uri.pathSegments.last;

      dados['collectionId'] = id;
      dados['collectionName'] = collectionName;
      if ((dados['supertype'] ?? '').toString().toLowerCase() == 'unknown') dados.remove('supertype');
      // A numeração impressa é a fonte de verdade. numberSort pode vir
      // preenchido incorretamente em exportações JP antigas.
      final numeroBruto = (dados['number'] ?? '').toString().trim();
      final numeroInicial = RegExp(r'(\d+)').firstMatch(numeroBruto);
      if (numeroInicial != null) {
        dados['numberSort'] = int.tryParse(numeroInicial.group(1)!);
      }
      dados['file'] = imageName;
      dados['language'] = 'Japanese';
      cartas.add(Carta(
        nome: (dados['name'] ?? '').toString(),
        arquivo: imagem ?? File('/__tcg_missing_jp_image__/${imageName.isEmpty ? (cardId.isEmpty ? 'unknown' : cardId) : imageName}'),
        dados: dados, collectionName: collectionName, collectionId: id,
      ));
    }
    _ordenarCartas(cartas, porNumeroAbsoluto: true);
    return cartas;
  }

  Future<int> _contarImagensDaColecao(Directory pasta) async {
    var total = 0;
    await for (final item in pasta.list(recursive: true, followLinks: false)) {
      if (item is! File) continue;
      final nome = item.path.toLowerCase();
      if (extensoesImagem.any((ext) => nome.endsWith(ext))) total++;
    }
    return total;
  }
  Future<void> importarColecaoManual() async {
    if (carregando) return;
    final permitido = await garantirPermissao();
    if (!permitido || !mounted) return;

    try {
      final caminho = await FilePicker.platform.getDirectoryPath(
        dialogTitle: 'Selecione a pasta da nova coleção',
      );
      if (caminho == null || caminho.trim().isEmpty || !mounted) return;

      final source = Directory(caminho);
      final imported = await CollectionImportService.importDirectory(
        source: source,
        destinationRoot: await CollectionImportService.resolveCollectionRoot(
          appRoot: Directory('/sdcard/meuapp'),
        ),
        sharedIndex: File('/sdcard/meuapp/dados_cartas.json'),
      );

      // Logo selection is optional. If the folder already contains a recognized
      // logo, the normal collection scan will find it; otherwise the user may
      // associate an image and have it registered automatically.
      var logoEncontradoNaPasta = false;
      await for (final entity in imported.directory.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final filename = entity.uri.pathSegments.last.toLowerCase();
        if (extensoesImagem.any(filename.endsWith) &&
            (filename.contains('logo') || filename.contains('symbol'))) {
          logoEncontradoNaPasta = true;
          break;
        }
      }
      if (!logoEncontradoNaPasta) {
        final logoPick = await FilePicker.platform.pickFiles(
          type: FileType.image,
          allowMultiple: false,
          dialogTitle: 'Selecione o logo de ${imported.name} (opcional)',
        );
        if (logoPick != null && logoPick.files.single.path != null) {
          try {
            await CollectionImportService.registerLogo(
              logoSource: File(logoPick.files.single.path!),
              collectionId: imported.id,
              logosDirectory: Directory('/sdcard/meuapp/logos'),
              logoCatalog: File('/sdcard/meuapp/logos/catalogo.json'),
            );
          } catch (e) {
            debugPrint('Coleção importada, mas não foi possível registrar o logo: $e');
          }
        }
      }

      _indiceCartasCache = null;
      _cartasPorColecao.clear();
      _cartasBuscaGlobalCache = null;
      await carregarColecoes();
      if (!mounted) return;
      // A release date is required for a new collection to be inserted at
      // the correct chronological position; an unknown date must not be
      // silently treated as the newest or oldest release.
      Colecao? colecaoImportada;
      for (final item in colecoes) {
        if (item.pasta.absolute.path == imported.directory.absolute.path) {
          colecaoImportada = item;
          break;
        }
      }
      if (colecaoImportada != null) {
        await _definirDataLancamento(colecaoImportada);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${imported.name} registrada: ${imported.cardCount} cartas e ${imported.imageCount} imagens.',
          ),
          duration: const Duration(seconds: 4),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Não foi possível importar'),
          content: Text(e.toString().replaceFirst('FormatException: ', '')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Fechar'),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _selecionarLogoColecao(Colecao colecao) async {
    final pick = await FilePicker.platform.pickFiles(
      type: FileType.image,
      allowMultiple: false,
      dialogTitle: 'Selecione o logo de ${colecao.nome}',
    );
    if (pick == null || pick.files.single.path == null || !mounted) return;

    final folderName = colecao.pasta.path.split(Platform.pathSeparator).last;
    final id = folderName.contains('_')
        ? folderName.substring(0, folderName.indexOf('_'))
        : folderName;
    try {
      await CollectionImportService.registerLogo(
        logoSource: File(pick.files.single.path!),
        collectionId: id,
        logosDirectory: Directory('/sdcard/meuapp/logos'),
        logoCatalog: File('/sdcard/meuapp/logos/catalogo.json'),
      );
      _indiceCartasCache = null;
      _cartasPorColecao.clear();
      _cartasBuscaGlobalCache = null;
      await carregarColecoes();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Logo de ${colecao.nome} atualizado.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Não foi possível registrar o logo: $e')),
      );
    }
  }

  Future<void> _definirDataLancamento(Colecao colecao) async {
    final folderName = colecao.pasta.path.split(Platform.pathSeparator).last;
    final id = folderName.contains('_') ? folderName.substring(0, folderName.indexOf('_')) : folderName;
    final catalog = File('/sdcard/meuapp/logos/catalogo.json');
    final decoded = await catalog.exists() ? jsonDecode(await catalog.readAsString()) : <dynamic>[];
    if (decoded is! List) throw const FormatException('Catálogo de coleções inválido.');
    final entries = decoded.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    Map<String, dynamic>? current;
    for (final entry in entries) {
      if (entry['id']?.toString() == id) { current = entry; break; }
    }
    final initial = DateTime.tryParse((current?['releaseDate'] ?? '').toString()) ?? DateTime.now();
    if (!mounted) return;
    final selected = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(1995),
      lastDate: DateTime(2035),
      helpText: 'Data de lançamento da coleção',
    );
    if (selected == null || !mounted) return;
    final entry = current ?? <String, dynamic>{'id': id};
    entry['releaseDate'] = selected.toIso8601String().substring(0, 10);
    if (current == null) entries.add(entry);
    final temp = File('${catalog.path}.tmp');
    await temp.writeAsString(const JsonEncoder.withIndent('  ').convert(entries), flush: true);
    if (await catalog.exists()) await catalog.delete();
    await temp.rename(catalog.path);
    await carregarColecoes();
    if (mounted) {
      final atualizada = colecoes.where((e) => e.nome.split('_').first == id).firstOrNull;
      if (atualizada != null) setState(() => colecaoSelecionada = atualizada);
    }
  }

  Future<void> carregarColecoes() async {
    setState(() { carregando = true; erroMsg = ''; });
    if (_bibliotecaJapan) {
      try {
        final permitido = await garantirPermissao();
        if (!permitido) {
          if (mounted) setState(() { erroMsg = 'Permissão de acesso aos arquivos não concedida.'; carregando = false; });
          return;
        }
        await _carregarColecoesJapan();
      } catch (e) {
        if (mounted) setState(() { erroMsg = 'Erro ao carregar coleções JP: $e'; carregando = false; });
      }
      return;
    }
    try {
      final permitido = await garantirPermissao();
      if (!permitido) {
        if (mounted) setState(() { erroMsg = 'Permissão de acesso aos arquivos não concedida.'; carregando = false; });
        return;
      }

      final pastaBase = Directory('/sdcard/meuapp');
      if (!await pastaBase.exists()) throw Exception('Pasta /sdcard/meuapp não encontrada.');
      final raiz = await CollectionImportService.resolveCollectionRoot(appRoot: pastaBase);
      final pastaLogos = Directory('/sdcard/meuapp/logos');
      final arquivosLogo = <String, String>{};
      final assetsLogo = <String, String>{};
      final ordemCatalogo = <String, int>{};
      final datasCatalogo = <String, DateTime>{};
      final anosCatalogo = <String, String>{};
      final totaisCatalogo = <String, int>{};
      final arquivoCatalogo = File('${pastaLogos.path}/catalogo.json');
      final registrosCatalogo = <String, Map<String, dynamic>>{};

      void incorporarCatalogo(dynamic dados) {
        if (dados is! List) return;
        for (final item in dados) {
          if (item is! Map) continue;
          final registro = Map<String, dynamic>.from(item);
          final id = registro['id']?.toString();
          if (id == null || id.isEmpty) continue;
          registrosCatalogo[id] = <String, dynamic>{
            ...?registrosCatalogo[id],
            ...registro,
          };
        }
      }

      // O catálogo leve empacotado no APK garante ordem e logos offline.
      try {
        incorporarCatalogo(jsonDecode(
          await rootBundle.loadString('assets/data/catalogo_colecoes.json'),
        ));
      } catch (erro) {
        debugPrint('Catálogo de coleções do APK indisponível: $erro');
      }
      // O catálogo externo pode sobrescrever datas/logos personalizados.
      if (await arquivoCatalogo.exists()) {
        try {
          incorporarCatalogo(jsonDecode(await arquivoCatalogo.readAsString()));
        } catch (erro) {
          debugPrint('Catálogo externo de coleções inválido: $erro');
        }
      }

      var indiceCatalogo = 0;
      for (final item in registrosCatalogo.values) {
        final id = item['id']?.toString();
        if (id == null || id.isEmpty) continue;
        final nomeArquivo = item['arquivo']?.toString().trim();
        if (nomeArquivo != null && nomeArquivo.isNotEmpty && nomeArquivo != 'null') {
          arquivosLogo[id] = nomeArquivo;
          assetsLogo[id] = 'assets/images/logos/$nomeArquivo';
        }
        ordemCatalogo[id] = int.tryParse((item['ordem'] ?? '').toString()) ?? indiceCatalogo;
        final data = DateTime.tryParse((item['releaseDate'] ?? item['dataLancamento'] ?? '').toString());
        if (data != null) datasCatalogo[id] = data;
        final anoRaw = item['ano'] ?? item['year'] ?? item['releaseYear'] ?? item['releaseDate'];
        final match = RegExp(r'(?:19|20)\d{2}').firstMatch(anoRaw?.toString() ?? '');
        if (match != null) anosCatalogo[id] = match.group(0)!;
        final total = int.tryParse((item['totalCartas'] ?? item['cardCount'] ?? '').toString());
        if (total != null && total > 0) totaisCatalogo[id] = total;
        indiceCatalogo++;
      }

      String idDaPasta(Directory pasta) {
        final nome = _nomePasta(pasta);
        final separador = nome.indexOf('_');
        return separador > 0 ? nome.substring(0, separador) : nome;
      }

      // A tela inicial precisa apenas dos nomes das pastas e do catálogo leve.
      // Não percorre centenas de milhares de imagens nem decodifica o índice
      // completo de cartas antes de exibir a grade.
      final pastas = <Directory>[];
      await for (final item in raiz.list(followLinks: false)) {
        if (item is Directory) pastas.add(item);
      }
      final agora = DateTime.now();
      final hoje = DateTime(agora.year, agora.month, agora.day);
      pastas.sort((a, b) {
        final energiaA = _colecaoDedicadaEnergia(_nomePasta(a));
        final energiaB = _colecaoDedicadaEnergia(_nomePasta(b));
        if (energiaA != energiaB) return energiaA ? 1 : -1;
        final idA = idDaPasta(a), idB = idDaPasta(b);
        final dataA = datasCatalogo[idA], dataB = datasCatalogo[idB];
        final futuraA = dataA != null && dataA.isAfter(hoje);
        final futuraB = dataB != null && dataB.isAfter(hoje);
        if (dataA != null && dataB != null) {
          if (futuraA != futuraB) return futuraA ? 1 : -1;
          final comparacaoData = futuraA
              ? dataA.compareTo(dataB)
              : dataB.compareTo(dataA);
          if (comparacaoData != 0) return comparacaoData;
        } else if (dataA != null) {
          return -1;
        } else if (dataB != null) {
          return 1;
        }
        final ordemA = ordemCatalogo[idA] ?? 999999;
        final ordemB = ordemCatalogo[idB] ?? 999999;
        if (ordemA != ordemB) return ordemA.compareTo(ordemB);
        return _nomePasta(a).toLowerCase().compareTo(_nomePasta(b).toLowerCase());
      });

      _indiceCartasCache = null;
      _cartasPorColecao.clear();
      _cartasBuscaGlobalCache = null;
      final resultado = <Colecao>[];
      for (final pasta in pastas) {
        final id = idDaPasta(pasta);
        final logoNome = arquivosLogo[id];
        File? logo;
        if (logoNome != null && logoNome.isNotEmpty) {
          final candidata = File('${pastaLogos.path}/$logoNome');
          if (await candidata.exists()) logo = candidata;
        }
        // Compatibilidade com logos locais antigos, sem varredura recursiva.
        if (logo == null) {
          for (final nomeLogo in const [
            'logo.png', 'logo.webp', 'logo.jpg', 'collection_logo.png',
            'set-logo.png', 'symbol.png', 'set.png',
          ]) {
            final candidata = File('${pasta.path}/$nomeLogo');
            if (await candidata.exists()) { logo = candidata; break; }
          }
        }
        resultado.add(Colecao(
          nome: _nomePasta(pasta),
          pasta: pasta,
          cartas: const <Carta>[],
          logo: logo,
          logoAsset: assetsLogo[id],
          ano: anosCatalogo[id] ?? RegExp(r'(?:19|20)\\d{2}').firstMatch(_nomePasta(pasta))?.group(0),
          totalCartas: totaisCatalogo[id] ?? 0,
        ));
      }

      if (!mounted) return;
      setState(() {
        colecoes = resultado;
        colecaoSelecionada = null;
        _cartasPorColecao.clear();
        _cartasBuscaGlobalCache = null;
        _indiceCartasCache = null;
        carregando = false;
      });

      // A contagem e o índice completo são preparados depois da primeira
      // renderização. Assim a abertura do app não espera a leitura de todos
      // os arquivos e metadados de todas as coleções.
      _preparacaoBuscaGlobal = null;
      unawaited(Future<void>.delayed(const Duration(milliseconds: 250), () async {
        if (!mounted) return;
        try {
          final indice = await _carregarIndiceCartas();
          final quantidades = <String, int>{};
          for (final chave in indice.keys) {
            final separador = chave.indexOf('|');
            if (separador > 0) {
              final id = chave.substring(0, separador);
              quantidades[id] = (quantidades[id] ?? 0) + 1;
            }
          }
          if (!mounted) return;
          setState(() {
            colecoes = colecoes.map((item) {
              final id = item.nome.split('_').first;
              final total = quantidades[id] ?? item.totalCartas;
              return Colecao(
                nome: item.nome, pasta: item.pasta, cartas: item.cartas,
                logo: item.logo, logoAsset: item.logoAsset, ano: item.ano, totalCartas: total,
              );
            }).toList();
          });
          // A busca global é preparada somente quando o usuário a solicita.
          // Evita varrer todas as imagens durante a inicialização.
        } catch (erro) {
          debugPrint('Atualização em segundo plano do catálogo falhou: $erro');
        }
      }));
    } catch (e) {
      if (mounted) setState(() { erroMsg = 'Erro ao carregar coleções: $e'; carregando = false; });
    }
  }

  Future<Map<String, Map<String, dynamic>>> _carregarIndiceCartas() async {
    if (_indiceCartasCache != null) return _indiceCartasCache!;

    final fontes = <String>[];
    final arquivoExterno = File('/sdcard/meuapp/dados_cartas.json');
    if (await arquivoExterno.exists()) {
      fontes.add(await arquivoExterno.readAsString());
    }
    fontes.add(await rootBundle.loadString('assets/data/dados_cartas.json'));

    // JSON grande é decodificado em isolate para não bloquear a interface.
    final resultado = await compute(_decodificarIndiceCartas, fontes);
    _indiceCartasCache = resultado;
    debugPrint('Índice de cartas carregado: ${resultado.length} registros.');
    return resultado;
  }

  String _slugDoArquivoLocal(String nomeArquivo) {
    final ponto = nomeArquivo.lastIndexOf('.');
    final semExtensao = ponto > 0 ? nomeArquivo.substring(0, ponto) : nomeArquivo;
    final separadorHash = semExtensao.indexOf('__');
    return separadorHash >= 0 ? semExtensao.substring(0, separadorHash) : semExtensao;
  }

  String _nomeLegivelDoSlug(String slug) => slug
      .replaceFirst(RegExp(r'-\d{1,4}-\d{1,4}$'), '')
      .replaceAll(RegExp(r'[-_]+'), ' ')
      .trim();

  // Fonte suplementar opcional: nunca substitui o índice internacional.
  Future<void> _complementarRaridadesInternacionais(Colecao colecao, List<Carta> cartas) async {
    final arquivo = File(colecao.pasta.path + '/cartas.json');
    if (!await arquivo.exists()) return;
    try {
      final raw = await compute(_decodificarJsonString, await arquivo.readAsString());
      if (raw is! Map || raw['cards'] is! List) return;

      final porSlug = <String, Map<String, dynamic>>{};
      final porNomeNumero = <String, List<Map<String, dynamic>>>{};
      String chaveNomeNumero(String nome, String numero) =>
          _normalizarChave(nome) + '|' + numero.replaceAll(RegExp(r'[^0-9/]'), '');

      String numeroCanonico(dynamic valor) {
        final texto = (valor ?? '').toString().trim();
        final match = RegExp(r'(\d{1,4}\s*/\s*\d{1,4})').firstMatch(texto);
        return match == null ? '' : match.group(1)!.replaceAll(RegExp(r'\s+'), '');
      }

      void registrarSlug(String valor, Map<String, dynamic> fonte) {
        var slug = valor.trim();
        if (slug.isEmpty) return;
        final uri = Uri.tryParse(slug);
        if (uri != null && uri.pathSegments.isNotEmpty) {
          slug = uri.pathSegments.last;
        }
        slug = slug.replaceFirst(RegExp(r'\.(html?|json)$', caseSensitive: false), '');
        slug = slug.split('?').first.split('#').first;
        final normalizado = _normalizarChave(slug);
        if (normalizado.isNotEmpty) porSlug.putIfAbsent(normalizado, () => fonte);
      }

      for (final item in raw['cards'] as List) {
        if (item is! Map) continue;
        final fonte = Map<String, dynamic>.from(item);
        final paginaRaw = fonte['dadosPagina'];
        final pagina = paginaRaw is Map ? paginaRaw : const <dynamic, dynamic>{};

        for (final campo in const ['slug', 'url', 'cardUrl', 'pageUrl']) {
          registrarSlug((fonte[campo] ?? '').toString(), fonte);
          registrarSlug((pagina[campo] ?? '').toString(), fonte);
        }

        final nome = (fonte['nome'] ?? fonte['name'] ??
            pagina['nome'] ?? pagina['name'] ?? '').toString().trim();

        var numero = '';
        for (final campo in const ['number', 'cardNumber', 'numero', 'card_number']) {
          numero = numeroCanonico(fonte[campo] ?? pagina[campo]);
          if (numero.isNotEmpty) break;
        }
        final texto = (pagina['textoPagina'] ?? fonte['textoPagina'] ??
            pagina['pageText'] ?? fonte['pageText'] ?? '').toString();
        if (numero.isEmpty && texto.isNotEmpty) {
          final match = RegExp(
            r'\bCard\s*(?:number|no\.?)\s*[:#-]?\s*(\d{1,4}\s*/\s*\d{1,4})',
            caseSensitive: false,
          ).firstMatch(texto);
          if (match != null) numero = numeroCanonico(match.group(1));
        }
        if (nome.isNotEmpty && numero.isNotEmpty) {
          porNomeNumero.putIfAbsent(chaveNomeNumero(nome, numero),
              () => <Map<String, dynamic>>[]).add(fonte);
        }
      }

      var correspondencias = 0;
      for (var i = 0; i < cartas.length; i++) {
        final carta = cartas[i];
        final dados = carta.dados;
        if (dados == null) continue;

        Map<String, dynamic>? fonte;
        final slugIndexado = _texto(dados, 'slug').trim();
        final arquivoIndexado = _arquivoDaCarta(dados);
        if (slugIndexado.isNotEmpty) {
          fonte = porSlug[_normalizarChave(slugIndexado)];
        }
        if (fonte == null && arquivoIndexado.isNotEmpty) {
          fonte = porSlug[_normalizarChave(_slugDoArquivoLocal(arquivoIndexado))];
        }

        if (fonte == null) {
          final nome = _texto(dados, 'name').trim().isNotEmpty
              ? _texto(dados, 'name').trim()
              : carta.nome.trim();
          final numero = numeroCanonico(_texto(dados, 'number'));
          if (nome.isNotEmpty && numero.isNotEmpty) {
            final candidatas = porNomeNumero[chaveNomeNumero(nome, numero)];
            if (candidatas != null && candidatas.length == 1) {
              fonte = candidatas.single;
            }
          }
        }
        if (fonte == null) continue;

        final paginaRaw = fonte['dadosPagina'];
        final pagina = paginaRaw is Map ? paginaRaw : const <dynamic, dynamic>{};
        final enriquecidos = Map<String, dynamic>.from(dados);
        final textoPagina = (pagina['textoPagina'] ?? fonte['textoPagina'] ??
            pagina['pageText'] ?? fonte['pageText'] ?? '').toString();
        if (textoPagina.isNotEmpty) enriquecidos['textoPagina'] = textoPagina;

        for (final campo in const [
          'characteristics', 'infoFooter', 'rarity', 'rarities',
          'rarityCode', 'rarityName', 'cardRarity',
        ]) {
          final valor = fonte[campo] ?? pagina[campo];
          if (valor != null && valor.toString().trim().isNotEmpty) {
            enriquecidos[campo] = valor;
          }
        }
        cartas[i] = Carta(
          nome: carta.nome,
          arquivo: carta.arquivo,
          dados: enriquecidos,
          collectionName: carta.collectionName,
          collectionId: carta.collectionId,
        );
        correspondencias++;
      }
      debugPrint('Metadados suplementares: $correspondencias correspondências em ' + cartas.length.toString() + ' cartas.');
    } catch (e) {
      debugPrint('Metadados suplementares ignorados: $e');
    }
  }

  Future<List<Carta>> _carregarCartasDaColecao(Colecao colecao) async {
    final id = colecao.nome.split('_').first;
    final cacheKey = (_bibliotecaJapan ? 'jp:' : 'int:') + id;
    if (_cartasPorColecao.containsKey(cacheKey)) return _cartasPorColecao[cacheKey]!;
    if (_bibliotecaJapan) {
      final cartasJapan = await _carregarCartasJapan(colecao);
      _cartasPorColecao[cacheKey] = cartasJapan;
      return cartasJapan;
    }
    final indice = await _carregarIndiceCartas();
    final imagensPorNome = <String, File>{};
    final imagensPorSlug = <String, File>{};
    await for (final item in colecao.pasta.list(recursive: true, followLinks: false)) {
      if (item is! File) continue;
      final nomeArquivo = item.uri.pathSegments.isNotEmpty ? item.uri.pathSegments.last : item.path.split(Platform.pathSeparator).last;
      final ponto = nomeArquivo.lastIndexOf('.');
      final ext = ponto >= 0 ? nomeArquivo.substring(ponto).toLowerCase() : '';
      if (!extensoesImagem.contains(ext)) continue;
      imagensPorNome[_normalizarChave(nomeArquivo)] = item;
      final slugLocal = _slugDoArquivoLocal(nomeArquivo);
      if (slugLocal.isNotEmpty) imagensPorSlug[_normalizarChave(slugLocal)] = item;
    }

    final cartas = <Carta>[];
    final slugsIndexados = <String>{};
    for (final entry in indice.entries) {
      if (!entry.key.startsWith('$id|')) continue;
      final dados = entry.value;
      if (dados['collectionId']?.toString() != id) continue;
      final nomeArquivo = _arquivoDaCarta(dados);
      final slug = _texto(dados, 'slug').trim();
      final chave = _normalizarChave(slug.isNotEmpty ? slug : nomeArquivo);
      if (chave.isNotEmpty) slugsIndexados.add(chave);
      final imagem = (nomeArquivo.isEmpty ? null : imagensPorNome[_normalizarChave(nomeArquivo)]) ??
          (slug.isEmpty ? null : imagensPorSlug[_normalizarChave(slug)]) ??
          (nomeArquivo.isEmpty ? null : imagensPorSlug[_normalizarChave(_slugDoArquivoLocal(nomeArquivo))]);
      final nomeDados = _texto(dados, 'name').trim();
      final nomeSemExtensao = nomeArquivo.contains('.') ? nomeArquivo.substring(0, nomeArquivo.lastIndexOf('.')) : nomeArquivo;
      cartas.add(Carta(
        nome: nomeDados.isNotEmpty ? nomeDados : (slug.isNotEmpty ? _nomeLegivelDoSlug(slug) : nomeSemExtensao),
        arquivo: imagem ?? File('/__tcg_missing_image__/' + (nomeArquivo.isEmpty ? slug : nomeArquivo)),
        dados: dados,
        collectionName: _texto(dados, 'collectionName').isNotEmpty ? _texto(dados, 'collectionName') : colecao.nome.replaceFirst(RegExp(r'^\d+_'), '').replaceAll('_', ' '),
        collectionId: id,
      ));
    }

    // Cada arquivo slug__hash.ext passa a ser reconhecido sem cadastro manual.
    for (final entry in imagensPorSlug.entries) {
      if (slugsIndexados.contains(entry.key)) continue;
      final arquivo = entry.value;
      final nomeArquivo = arquivo.uri.pathSegments.last;
      final slug = _slugDoArquivoLocal(nomeArquivo);
      if (slug.isEmpty) continue;
      final numeroMatch = RegExp(r'-(\d{1,4})-(\d{1,4})$').firstMatch(slug);
      final numero = numeroMatch == null ? null : int.tryParse(numeroMatch.group(1)!);
      final total = numeroMatch == null ? null : int.tryParse(numeroMatch.group(2)!);
      final nomeColecao = colecao.nome.replaceFirst(RegExp(r'^\d+_'), '').replaceAll('_', ' ');
      final dados = <String, dynamic>{
        'collectionId': id, 'collectionName': nomeColecao, 'slug': slug, 'file': nomeArquivo,
        'name': _nomeLegivelDoSlug(slug),
        'number': numero == null ? '' : numero.toString().padLeft(3, '0') + '/' + (total?.toString() ?? ''),
        'numberSort': numero, 'supertype': 'Unknown', 'types': <String>[], 'needsReview': true,
      };
      cartas.add(Carta(
        nome: _nomeLegivelDoSlug(slug).isEmpty ? slug : _nomeLegivelDoSlug(slug),
        arquivo: arquivo, dados: dados, collectionName: nomeColecao, collectionId: id,
      ));
    }

    // Complemento opcional; preserva todas as cartas e o carregamento original.
    await _complementarRaridadesInternacionais(colecao, cartas);
    _ordenarCartas(cartas, porNumeroAbsoluto: true);
    _cartasPorColecao[cacheKey] = cartas;
    return cartas;
  }

  Future<void> _abrirColecao(Colecao colecao) async {
    if (carregandoColecao) return;
    setState(() => carregandoColecao = true);
    try {
      final cartas = await _carregarCartasDaColecao(colecao);
      if (!mounted) return;
      setState(() { colecaoSelecionada = Colecao(nome: colecao.nome, pasta: colecao.pasta, cartas: cartas, logo: colecao.logo, logoAsset: colecao.logoAsset, ano: colecao.ano, totalCartas: colecao.totalCartas); carregandoColecao = false; });
    } catch (e) { if (mounted) setState(() { carregandoColecao = false; erroMsg = 'Erro ao abrir coleção: $e'; }); }
  }
  String _arquivoDaCarta(Map<String, dynamic>? dados) {
    final direto = _texto(dados, 'file').trim();
    if (direto.isNotEmpty) return direto.replaceAll('\\\\', '/').split('/').last;
    final arquivos = dados?['files'];
    if (arquivos is List) {
      for (final item in arquivos) {
        final caminho = item?.toString().trim() ?? '';
        if (caminho.isNotEmpty) return caminho.replaceAll('\\\\', '/').split('/').last;
      }
    }
    return '';
  }

  String _normalizarChave(String valor) => valor
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();

  int _ordemTipoPokemon(Carta carta) {
    const ordem = <String, int>{
      'grass': 0, 'fire': 1, 'water': 2, 'lightning': 3,
      'psychic': 4, 'fighting': 5, 'darkness': 6, 'metal': 7,
      'fairy': 8, 'dragon': 9, 'colorless': 10,
    };
    final tipos = _tiposDaCarta(carta);
    if (tipos.isEmpty) return 99;
    return ordem[_tipoCanonico(tipos.first)] ?? 99;
  }

  String _textoCampos(Map<String, dynamic>? dados, List<String> chaves) {
    if (dados == null) return '';
    final partes = <String>[];
    for (final chave in chaves) {
      final valor = dados[chave];
      if (valor is List) {
        partes.addAll(valor.map((e) => e.toString()));
      } else if (valor != null) {
        partes.add(valor.toString());
      }
    }
    return _normalizarChave(partes.join(' '));
  }

  int _ordemTreinador(Carta carta) {
    // O índice legado destas quatro expansões marcou todos os Treinadores
    // como Stadium. Corrige o subtipo pelo nome impresso da carta.
    if (const {'1153', '1130', '1121', '1118'}.contains(carta.collectionId)) {
      final nome = _normalizarChave(carta.nome);
      const estadios = {
        'holon legacy', 'mt moon', 'high pressure system', 'low pressure system',
      };
      const apoiadores = {
        'copycat', 'holon mentor', 'island hermit', "mr stone s project",
        'professor elm s training method', 'professor oak s research',
        'tv reporter', 'bill s maintenance', 'celio s network',
        'prof oak s research', 'mr briney s compassion',
      };
      const ferramentas = {
        'buffer piece', 'strength charm', 'balloon berry', 'giant cape',
        'rescue scarf', 'exp all',
      };
      if (estadios.contains(nome)) return 1;
      if (apoiadores.contains(nome)) return 2;
      if (ferramentas.contains(nome)) return 3;
      return 0;
    }
    final dados = carta.dados;
    final subtipo = _textoCampos(dados, [
      'trainerSubtype', 'trainerType', 'subtype', 'subtypes',
      'cardType', 'category',
    ]);
    if (subtipo.contains('stadium') || subtipo.contains('estadio')) return 1;
    if (subtipo.contains('supporter') || subtipo.contains('apoiador')) return 2;
    if (subtipo.contains('pokemon tool') ||
        subtipo.contains('tool') ||
        subtipo.contains('ferramenta')) return 3;
    if (subtipo.contains('item') || subtipo.contains('item')) return 0;
    // Em índices antigos, cartas de Treinador sem subtipo explícito
    // são tratadas como Itens para não misturá-las aos demais grupos.
    return 0;
  }

  bool _ehEnergiaBasica(Carta carta) {
    final dados = carta.dados;
    final categoria = _textoCampos(dados, ['energyCategory', 'energyType', 'subtypes']);
    final nome = _normalizarChave(carta.nome);
    if (categoria.contains('special') || categoria.contains('especial')) return false;
    if (categoria.contains('basic') || categoria.contains('basica')) return true;
    if (nome.contains('special energy') || nome.contains('energia especial')) return false;
    if (nome.contains('basic energy') || nome.contains('energia basica')) return true;
    // Nos metadados antigos, energyType sozinho identifica Energia Básica.
    if (_texto(dados, 'energyType').trim().isNotEmpty) return true;
    return false;
  }

  int _ordemEnergia(Carta carta) {
    if (!_ehEnergiaBasica(carta)) return 100;
    final energia = _texto(carta.dados, 'energyType').trim();
    final nome = _normalizarChave(carta.nome);
    final tipo = _tipoCanonico(energia.isNotEmpty ? energia : nome
        .replaceAll(' basic energy', '')
        .replaceAll(' energy', '')
        .replaceAll(' energia basica', '')
        .replaceAll(' energia', ''));
    const ordem = <String, int>{
      'grass': 0, 'fire': 1, 'water': 2, 'lightning': 3,
      'psychic': 4, 'fighting': 5, 'darkness': 6, 'metal': 7,
      'fairy': 8, 'dragon': 9, 'colorless': 10,
    };
    return ordem[tipo] ?? 99;
  }

  String _chaveAlfabetica(Carta carta) {
    final nome = _normalizarChave(carta.nome);
    return nome;
  }

  int? _numeroDaColecao(Carta carta) {
    final dados = carta.dados;

    // Usa o número impresso antes da barra, sem confundir o código da expansão.
    int? extrairNumero(String valor) {
      final partePrincipal = valor.split('/').first.trim();
      final match = RegExp(r'(\d+)\s*$').firstMatch(partePrincipal);
      if (match == null) return null;
      final numero = int.tryParse(match.group(1)!);
      return numero != null && numero > 0 ? numero : null;
    }

    // Exportações JP antigas podem armazenar o número real no texto descritivo.
    String textoRecursivo(dynamic valor) {
      if (valor == null) return '';
      if (valor is Map) {
        return valor.values.map(textoRecursivo).where((v) => v.isNotEmpty).join(' ');
      }
      if (valor is Iterable) {
        return valor.map(textoRecursivo).where((v) => v.isNotEmpty).join(' ');
      }
      return valor.toString();
    }

    for (final campo in const ['number', 'collectorNumber', 'cardNumber', 'localId']) {
      final numero = extrairNumero(_texto(dados, campo).trim());
      if (numero != null) return numero;
    }

    int? numeroNoTexto(String texto, {bool exigirRotulo = false}) {
      final padrao = exigirRotulo
          ? RegExp(r'card\s*number\s*[:#]?\s*(\d+)\s*/', caseSensitive: false)
          : RegExp(r'(\d+)\s*/\s*\d+');
      final match = padrao.firstMatch(texto);
      if (match == null) return null;
      final numero = int.tryParse(match.group(1)!);
      return numero != null && numero > 0 ? numero : null;
    }

    for (final campo in const ['infoFooter', 'characteristics']) {
      final numero = numeroNoTexto(textoRecursivo(dados?[campo]), exigirRotulo: true);
      if (numero != null) return numero;
    }

    // O título pode conter "Black Bolt 001/086", sem o rótulo Card number.
    final numeroTitulo = numeroNoTexto(_texto(dados, 'title'));
    if (numeroTitulo != null) return numeroTitulo;

    // Mantém compatibilidade com índices legados, mas ignora numberSort=0.
    final numeroSort = int.tryParse(_texto(dados, 'numberSort').trim());
    if (numeroSort != null && numeroSort > 0) return numeroSort;

    final id = _texto(dados, 'id').trim();
    final idMatch = RegExp(r'[-_](\d+)$').firstMatch(id);
    final numeroId = idMatch == null ? null : int.tryParse(idMatch.group(1)!);
    return numeroId != null && numeroId > 0 ? numeroId : null;
  }

  Iterable<String> _valoresDeRaridade(dynamic valor) sync* {
    if (valor == null) return;
    if (valor is String || valor is num) {
      yield valor.toString();
      return;
    }
    if (valor is Iterable) {
      for (final item in valor) {
        yield* _valoresDeRaridade(item);
      }
      return;
    }
    if (valor is Map) {
      for (final chave in const [
        'name', 'code', 'value', 'label', 'rarity', 'rarityCode',
        'rarity_code', 'rarityName', 'rarity_name',
      ]) {
        if (valor.containsKey(chave)) {
          yield* _valoresDeRaridade(valor[chave]);
        }
      }
    }
  }

  bool _ehRaridadeARouSuperior(Carta carta) {
    final dados = carta.dados;
    if (dados == null) return false;

    // Os catálogos internacional e japonês podem usar nomes de campo
    // diferentes, e algumas versões armazenam a raridade como objeto/lista.
    const campos = <String>[
      'rarity', 'rarities', 'rarityCode', 'rarity_code',
      'rarityName', 'rarity_name', 'rarityType', 'rarity_type',
      'cardRarity', 'card_rarity', 'rarityLabel', 'rarity_label',
    ];
    final valores = <String>[];
    for (final campo in campos) {
      if (dados.containsKey(campo)) {
        valores.addAll(_valoresDeRaridade(dados[campo]));
      }
    }

    // Exportações do TCG Collector (principalmente as japonesas) guardam
    // a raridade em characteristics/infoFooter como texto:
    // ["Rarity Art Rare (AR)", "Rarity", "Art Rare (AR)"].
    for (final campo in const ['characteristics', 'infoFooter']) {
      if (dados.containsKey(campo)) {
        valores.addAll(_valoresDeRaridade(dados[campo]));
      }
    }

    // Nas páginas internacionais, a exportação antiga registra a raridade
    // apenas no texto corrido: "... Card number 1/168 Rarity Ultra Rare
    // Illustrators ...". Extrai somente o trecho após "Rarity" para evitar
    // falsos positivos causados por palavras do texto de ataques/descrições.
    final textoPagina = dados['textoPagina']?.toString() ?? '';
    if (textoPagina.isNotEmpty) {
      final match = RegExp(
        r'\bRarity\s*[:#-]?\s*(.+?)(?=\s+Illustrators?\b|\s+Pok[eé]dex\b|\s+Card format\b|$)',
        caseSensitive: false,
      ).firstMatch(textoPagina);
      if (match != null) valores.add(match.group(1)!);
    }

    if (valores.isEmpty) return false;

    const siglas = <String>{
      'ar', 'sar', 'sr', 'ur', 'hr', 'chr', 'csr', 'ir', 'sir',
      'rrr',
    };
    const nomes = <String>[
      'art rare',
      'special art rare',
      'character rare',
      'character super rare',
      'illustration rare',
      'special illustration rare',
      'ultra rare',
      'super rare',
      'hyper rare',
      'secret rare',
      'triple rare',
      'ace spec rare',
      'amazing rare',
      'radiant rare',
      'shiny rare',
      'shiny ultra rare',
      'shiny secret rare',
      'rainbow rare',
      'rare rainbow',
      'rare secret',
      'rare shiny',
      'rare ultra',
      'rare holo gx',
      'rare holo v',
      'rare holo vmax',
      'rare holo vstar',
      'rare prime',
      'full art',
    ];

    for (final valor in valores) {
      final normalizada = _normalizarChave(valor);
      final tokens = normalizada.split(' ').where((v) => v.isNotEmpty).toSet();
      if (tokens.any(siglas.contains) || nomes.any(normalizada.contains)) {
        return true;
      }
    }
    return false;
  }

  void _ordenarCartas(List<Carta> cartas, {bool porNumeroAbsoluto = false}) {
    if (porNumeroAbsoluto) {
      // Biblioteca internacional: todas as categorias seguem a numeração
      // impressa da coleção, sem separar Pokémon, Treinadores ou Energias.
      cartas.sort((a, b) {
        final numeroA = _numeroDaColecao(a);
        final numeroB = _numeroDaColecao(b);
        if (numeroA != null && numeroB != null) {
          final comparacao = numeroA.compareTo(numeroB);
          if (comparacao != 0) return comparacao;
        } else if (numeroA != null) {
          return -1;
        } else if (numeroB != null) {
          return 1;
        }

        final nome = _chaveAlfabetica(a).compareTo(_chaveAlfabetica(b));
        if (nome != 0) return nome;
        final slugA = _texto(a.dados, 'slug');
        final slugB = _texto(b.dados, 'slug');
        return slugA.compareTo(slugB);
      });
      return;
    }

    // Mantém intacta a organização atual da biblioteca japonesa.
    int grupo(Carta carta) {
      final categoria = _categoriaDaCarta(carta);
      if (categoria == 'Pokémon') return 0;
      if (categoria == 'Treinador / não identificado') return 1;
      if (categoria == 'Energia') return 2;
      return 3;
    }

    cartas.sort((a, b) {
      final raridadeA = _ehRaridadeARouSuperior(a) ? 1 : 0;
      final raridadeB = _ehRaridadeARouSuperior(b) ? 1 : 0;
      if (raridadeA != raridadeB) return raridadeA.compareTo(raridadeB);

      final ga = grupo(a), gb = grupo(b);
      if (ga != gb) return ga.compareTo(gb);

      if (ga == 0) {
        final tipo = _ordemTipoPokemon(a).compareTo(_ordemTipoPokemon(b));
        if (tipo != 0) return tipo;
        final numeroA = _numeroDaColecao(a);
        final numeroB = _numeroDaColecao(b);
        if (numeroA != null && numeroB != null) {
          final numero = numeroA.compareTo(numeroB);
          if (numero != 0) return numero;
        } else if (numeroA != null) {
          return -1;
        } else if (numeroB != null) {
          return 1;
        }
        final nome = _chaveAlfabetica(a).compareTo(_chaveAlfabetica(b));
        if (nome != 0) return nome;
      } else if (ga == 1) {
        final sub = _ordemTreinador(a).compareTo(_ordemTreinador(b));
        if (sub != 0) return sub;
        final nome = _chaveAlfabetica(a).compareTo(_chaveAlfabetica(b));
        if (nome != 0) return nome;
      } else if (ga == 2) {
        final basicaA = _ehEnergiaBasica(a) ? 0 : 1;
        final basicaB = _ehEnergiaBasica(b) ? 0 : 1;
        if (basicaA != basicaB) return basicaA.compareTo(basicaB);
        if (basicaA == 0) {
          final tipo = _ordemEnergia(a).compareTo(_ordemEnergia(b));
          if (tipo != 0) return tipo;
        }
        final nome = _chaveAlfabetica(a).compareTo(_chaveAlfabetica(b));
        if (nome != 0) return nome;
      }

      final slugA = _texto(a.dados, 'slug');
      final slugB = _texto(b.dados, 'slug');
      return slugA.compareTo(slugB);
    });
  }
  String _nomeExibicao(Colecao item) =>
      item.nome.replaceFirst(RegExp(r'^\\d+_'), '').replaceAll('_', ' ');

  Future<void> _abrirBuscaColecao() async {
    if (colecoes.isEmpty) return;
    final controller = TextEditingController();
    final selecionada = await showModalBottomSheet<Colecao>(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, atualizarBusca) {
          final termo = controller.text.trim().toLowerCase();
          final resultados = colecoes.where((item) {
            final id = item.nome.split('_').first;
            return termo.isEmpty || _nomeExibicao(item).toLowerCase().contains(termo) ||
                id.contains(termo) || (item.ano ?? '').contains(termo) ||
                item.nome.toLowerCase().contains(termo);
          }).toList();
          return SafeArea(child: Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, MediaQuery.of(sheetContext).viewInsets.bottom + 16),
            child: SizedBox(height: MediaQuery.of(sheetContext).size.height * 0.72,
              child: Column(children: [
                const Align(alignment: Alignment.centerLeft, child: Text('Buscar coleção', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600))),
                const SizedBox(height: 12),
                TextField(controller: controller, autofocus: true, onChanged: (_) => atualizarBusca(() {}),
                  decoration: InputDecoration(hintText: 'Nome, ID ou ano (ex.: 151, 2023)', prefixIcon: const Icon(Icons.search),
                    suffixIcon: controller.text.isEmpty ? null : IconButton(icon: const Icon(Icons.clear), onPressed: () { controller.clear(); atualizarBusca(() {}); }),
                    border: const OutlineInputBorder())),
                const SizedBox(height: 8),
                Align(alignment: Alignment.centerLeft, child: Text('${resultados.length} coleções encontradas', style: Theme.of(context).textTheme.bodySmall)),
                const SizedBox(height: 4),
                Expanded(child: resultados.isEmpty ? const Center(child: Text('Nenhuma coleção corresponde à busca.')) :
                  ListView.separated(itemCount: resultados.length, separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final item = resultados[index]; final id = item.nome.split('_').first;
                      return ListTile(leading: SizedBox(width: 52, height: 52, child: _imagemLogo(item)),
                        title: Text(_nomeExibicao(item), maxLines: 2, overflow: TextOverflow.ellipsis),
                        subtitle: Text('ID $id${item.ano == null ? '' : ' • ${item.ano}'} • ${item.totalCartas} cartas'),
                        onTap: () => Navigator.pop(sheetContext, item));
                    })),
              ]),
            ),
          ));
        },
      ),
    );
    controller.dispose();
    if (selecionada != null && mounted) {
      _catalogoScrollOffset = _catalogoScrollController.hasClients
          ? _catalogoScrollController.offset
          : _catalogoScrollOffset;
      await _abrirColecao(selecionada);
    }
  }


  String _texto(Map<String, dynamic>? dados, String chave) => (dados?[chave] ?? '').toString();

  List<String> _tiposDaCarta(Carta carta) {
    final value = carta.dados?['types'];
    if (value is List && value.isNotEmpty) {
      final tipos = value.map((item) => item.toString().trim())
          .where((item) => item.isNotEmpty).toList();
      if (tipos.isEmpty) return <String>[];

      // Nestas quatro expansões o primeiro ícone é sempre o logo da coleção,
      // não o tipo impresso da carta. O segundo ícone é o tipo do Pokémon.
      if (const {'1153', '1130', '1121', '1118'}.contains(carta.collectionId)) {
        return tipos.length > 1 ? <String>[tipos[1]] : <String>[];
      }
      return <String>[tipos.first];
    }
    final energy = _texto(carta.dados, 'energyType').trim();
    return energy.isEmpty ? <String>[] : <String>[energy];
  }

  String _tipoCanonico(String valor) {
    final normalizado = _normalizarChave(valor);
    const aliases = {
      'grama': 'grass', 'planta': 'grass',
      'fogo': 'fire', 'agua': 'water',
      'eletrico': 'lightning', 'raios': 'lightning',
      'psiquico': 'psychic', 'lutador': 'fighting',
      'sombrio': 'darkness', 'noturno': 'darkness',
      'metalico': 'metal', 'metal': 'metal',
      'fada': 'fairy', 'dragao': 'dragon', 'incolor': 'colorless',
    };
    return aliases[normalizado] ?? normalizado;
  }

  String _categoriaDaCarta(Carta carta) {
    final dados = carta.dados ?? const <String, dynamic>{};

    // IDs e faixas impressas das cartas nas expansões cujo índice antigo
    // capturou o logo da coleção como tipo e "Trainer/Stadium" como categoria.
    // A numeração separa inequivocamente Pokémon, Treinadores e Energias.
    final numero = int.tryParse(
      _texto(dados, 'number').split('/').first.trim(),
    ) ?? int.tryParse(_texto(dados, 'numberSort'));
    final idColecao = carta.collectionId.isNotEmpty
        ? carta.collectionId
        : _texto(dados, 'collectionId');
    if (numero != null) {
      const treinadores = <String, Set<int>>{
        '1153': {113, 114, 115, 116},
        '1130': {72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83},
        '1121': {87, 88, 89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99, 100, 101, 102},
        '1118': {82, 83, 84, 85, 86, 87, 88},
      };
      const energias = <String, Set<int>>{
        '1153': {117, 118},
        '1130': {84, 85, 86, 87, 88, 89},
        '1121': {103},
      };
      if (energias[idColecao]?.contains(numero) ?? false) return 'Energia';
      if (treinadores[idColecao]?.contains(numero) ?? false) {
        return 'Treinador / não identificado';
      }
      if (treinadores.containsKey(idColecao)) return 'Pokémon';
    }

    final supertype = _normalizarChave(_texto(dados, 'supertype'));
    final energyType = _texto(dados, 'energyType').trim();
    final energyCategory = _texto(dados, 'energyCategory').trim();
    final nome = _normalizarChave(
      _texto(dados, 'name').trim().isNotEmpty ? _texto(dados, 'name') : carta.nome,
    );
    final types = dados['types'];
    final temTipo = types is List &&
        types.any((item) => item.toString().trim().isNotEmpty);

    // Alguns índices antigos marcaram todas as cartas como Trainer/Stadium.
    // Neles, Pokémon e Energias ainda conservam o tipo impresso; use esses
    // sinais para corrigir a categoria sem reclassificar Trainers sem tipo.
    final pareceEnergia = energyType.isNotEmpty || energyCategory.isNotEmpty ||
        nome.endsWith(' energy') || nome.endsWith(' energia');
    if (supertype == 'energy' || supertype == 'energia' || pareceEnergia) {
      return 'Energia';
    }
    if (supertype == 'pokemon' || supertype == 'pokémon') return 'Pokémon';
    if ((supertype == 'trainer' || supertype == 'treinador') && temTipo) {
      return 'Pokémon';
    }
    if (supertype == 'trainer' || supertype == 'treinador') {
      return 'Treinador / não identificado';
    }

    final stage = _normalizarChave(_texto(dados, 'stage'));
    const estagiosPokemon = {
      'basic', 'stage 1', 'stage 2', 'vmax', 'vstar',
      'level up', 'break', 'legend', 'v union', 'restored',
    };
    final temEvolucaoPokemon = _texto(dados, 'evolvesFrom').trim().isNotEmpty;
    if (temTipo || estagiosPokemon.contains(stage) || temEvolucaoPokemon) {
      return 'Pokémon';
    }
    return 'Treinador / não identificado';
  }
  String _raridadeDaCarta(Carta carta) {
    final value = carta.dados?['rarity'] ?? carta.dados?['rarities'];
    if (value is List) return value.map((e) => e.toString()).join(', ');
    return (value ?? '').toString();
  }

  bool _cartaPassaFiltros(Carta carta) {
    final tipoOk = filtroTipo == 'Todos' || _tiposDaCarta(carta).any((t) => _tipoCanonico(t) == _tipoCanonico(filtroTipo));
    final raridade = _raridadeDaCarta(carta);
    final raridadeOk = filtroRaridade == 'Todas' || (raridade.isNotEmpty && raridade == filtroRaridade);
    final categoriaOk = filtroCategoria == 'Todas' || _categoriaDaCarta(carta) == filtroCategoria;
    return tipoOk && raridadeOk && categoriaOk;
  }

  Future<void> _abrirFiltrosColecao() async {
    final cartas = colecaoSelecionada?.cartas ?? <Carta>[];
    final tipos = <String>{};
    final raridades = <String>{};
    final categorias = <String>{};
    for (final carta in cartas) {
      tipos.addAll(_tiposDaCarta(carta));
      final raridade = _raridadeDaCarta(carta);
      if (raridade.isNotEmpty) raridades.add(raridade);
      categorias.add(_categoriaDaCarta(carta));
    }
    final tiposOrdenados = tipos.toList()..sort();
    final raridadesOrdenadas = raridades.toList()..sort();
    final categoriasOrdenadas = categorias.toList()..sort();
    var tipo = tipos.contains(filtroTipo) ? filtroTipo : 'Todos';
    var raridade = raridades.contains(filtroRaridade) ? filtroRaridade : 'Todas';
    var categoria = categorias.contains(filtroCategoria) ? filtroCategoria : 'Todas';
    await showModalBottomSheet<void>(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, atualizar) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('Filtros da coleção', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: tipo, isExpanded: true,
                decoration: const InputDecoration(labelText: 'Tipo', border: OutlineInputBorder()),
                items: ['Todos', ...tiposOrdenados].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
                onChanged: (v) => atualizar(() => tipo = v ?? 'Todos'),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: raridade, isExpanded: true,
                decoration: const InputDecoration(labelText: 'Raridade', border: OutlineInputBorder()),
                items: ['Todas', ...raridadesOrdenadas].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
                onChanged: raridades.isEmpty ? null : (v) => atualizar(() => raridade = v ?? 'Todas'),
              ),
              if (raridades.isEmpty)
                const Padding(padding: EdgeInsets.only(top: 4), child: Text('O índice atual não possui dados de raridade; esse filtro será ativado quando o campo estiver disponível.', style: TextStyle(fontSize: 12))),
              const SizedBox(height: 12),
              if (categorias.length == 1 && categorias.first == 'Trainer • Stadium')
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: Text('A categoria do índice está inconsistente: todas as cartas aparecem como Trainer • Stadium. O filtro será confiável após corrigirmos esses metadados.', style: TextStyle(fontSize: 12)),
                ),
              DropdownButtonFormField<String>(
                value: categoria, isExpanded: true,
                decoration: const InputDecoration(labelText: 'Categoria', border: OutlineInputBorder()),
                items: ['Todas', ...categoriasOrdenadas].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
                onChanged: (v) => atualizar(() => categoria = v ?? 'Todas'),
              ),
              const SizedBox(height: 16),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: () {
                  setState(() { filtroTipo = 'Todos'; filtroRaridade = 'Todas'; filtroCategoria = 'Todas'; });
                  Navigator.pop(sheetContext);
                }, child: const Text('Limpar'))),
                const SizedBox(width: 12),
                Expanded(child: FilledButton(onPressed: () {
                  setState(() { filtroTipo = tipo; filtroRaridade = raridade; filtroCategoria = categoria; });
                  Navigator.pop(sheetContext);
                }, child: const Text('Aplicar filtros'))),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Future<void>? _preparacaoBuscaGlobal;

  Future<void> _montarCacheBuscaGlobal() async {
    final modoAtual = _bibliotecaJapan ? 'jp' : 'int';
    if (_bibliotecaJapan) {
      final cartasJapan = <Carta>[];
      for (final colecao in colecoes) {
        await Future<void>.delayed(Duration.zero);
        if (!mounted || !_bibliotecaJapan) return;
        cartasJapan.addAll(await _carregarCartasDaColecao(colecao));
      }
      if (_bibliotecaJapan) {
        _cartasBuscaGlobalCache = cartasJapan;
        _modoCartasBuscaGlobalCache = modoAtual;
      }
      return;
    }
    final indiceCompleto = await _carregarIndiceCartas();
    if (_cartasBuscaGlobalCache == null) {
    final colecoesPorId = <String, Colecao>{
      for (final colecao in colecoes) colecao.nome.split('_').first: colecao,
    };
    // O cache de coleções só contém imagens das coleções já abertas.
    // Para a busca global, indexamos os arquivos reais de todas as pastas.
    final imagensPorChave = <String, File>{};
    final imagensPorSlug = <String, File>{};
    for (final colecao in colecoes) {
      // Cede um frame entre coleções para manter o indicador e os toques responsivos.
      await Future<void>.delayed(Duration.zero);
      if (!mounted) return;
      final id = colecao.nome.split('_').first;
      await for (final item in colecao.pasta.list(recursive: true, followLinks: false)) {
        if (item is! File) continue;
        final nomeArquivo = item.uri.pathSegments.isNotEmpty ? item.uri.pathSegments.last : item.path.split(Platform.pathSeparator).last;
        final ponto = nomeArquivo.lastIndexOf('.');
        final ext = ponto >= 0 ? nomeArquivo.substring(ponto).toLowerCase() : '';
        if (!extensoesImagem.contains(ext)) continue;
        final chaveArquivo = id + '|' + _normalizarChave(nomeArquivo);
        imagensPorChave[chaveArquivo] = item;
        final slugLocal = _slugDoArquivoLocal(nomeArquivo);
        if (slugLocal.isNotEmpty) {
          final chaveSlug = id + '|' + _normalizarChave(slugLocal);
          imagensPorChave[chaveSlug] = item;
          imagensPorSlug[chaveSlug] = item;
        }
      }
    }
    final cartasPreparadas = <Carta>[];
    for (final entry in indiceCompleto.entries) {
      final dados = entry.value;
      final id = _texto(dados, 'collectionId');
      final arquivo = _arquivoDaCarta(dados);
      if (id.isEmpty) continue;
      final imagem = arquivo.isEmpty
          ? null
          : imagensPorChave['$id|${_normalizarChave(arquivo)}'];
      final colecao = colecoesPorId[id];
      final nome = _texto(dados, 'name').trim();
      final slug = _texto(dados, 'slug').trim();
      final identificadorVisual = arquivo.isNotEmpty
          ? arquivo
          : (slug.isNotEmpty ? slug : 'carta_sem_imagem');
      final nomeColecao = _texto(dados, 'collectionName').trim();
      cartasPreparadas.add(Carta(
        nome: nome.isNotEmpty ? nome : (slug.isNotEmpty ? slug : identificadorVisual),
        arquivo: imagem ?? File('/__tcg_missing_image__/$identificadorVisual'),
        dados: dados,
        collectionName: nomeColecao.isNotEmpty
            ? nomeColecao
            : (colecao?.nome.replaceFirst(RegExp(r'^\\d+_'), '').replaceAll('_', ' ') ?? ''),
        collectionId: id,
      ));
    }
    // Inclui também imagens locais que ainda não possuem registro no índice.
    final chavesIndexadas = <String>{};
    for (final carta in cartasPreparadas) {
      final slug = _texto(carta.dados, 'slug').trim();
      final arquivo = _arquivoDaCarta(carta.dados);
      final identificador = slug.isNotEmpty ? slug : _slugDoArquivoLocal(arquivo);
      if (identificador.isNotEmpty) chavesIndexadas.add(carta.collectionId + '|' + _normalizarChave(identificador));
    }
    for (final entry in imagensPorSlug.entries) {
      if (chavesIndexadas.contains(entry.key)) continue;
      final separador = entry.key.indexOf('|');
      if (separador <= 0) continue;
      final id = entry.key.substring(0, separador);
      final slug = entry.key.substring(separador + 1);
      final colecao = colecoesPorId[id];
      if (colecao == null) continue;
      final nomeColecao = colecao.nome.replaceFirst(RegExp(r'^\\d+_'), '').replaceAll('_', ' ');
      final nome = _nomeLegivelDoSlug(slug);
      final partes = slug.split('-');
      final numero = partes.length >= 2 ? int.tryParse(partes[partes.length - 2]) : null;
      final total = partes.isNotEmpty ? int.tryParse(partes.last) : null;
      final dados = <String, dynamic>{
        'collectionId': id, 'collectionName': nomeColecao, 'slug': slug,
        'file': entry.value.uri.pathSegments.last, 'name': nome,
        'number': numero == null ? '' : numero.toString().padLeft(3, '0') + '/' + (total?.toString() ?? ''),
        'numberSort': numero, 'supertype': 'Unknown', 'types': <String>[], 'needsReview': true,
      };
      cartasPreparadas.add(Carta(nome: nome.isEmpty ? slug : nome, arquivo: entry.value, dados: dados, collectionName: nomeColecao, collectionId: id));
    }
    if ((_bibliotecaJapan ? 'jp' : 'int') == modoAtual) {
      _cartasBuscaGlobalCache = cartasPreparadas;
      _modoCartasBuscaGlobalCache = modoAtual;
    }
    }
  }

  Future<void> _prepararCacheBuscaGlobal() {
    final modoAtual = _bibliotecaJapan ? 'jp' : 'int';
    if (_modoCartasBuscaGlobalCache != modoAtual) {
      _cartasBuscaGlobalCache = null;
      _preparacaoBuscaGlobal = null;
      _modoCartasBuscaGlobalCache = modoAtual;
    }
    if (_cartasBuscaGlobalCache != null) return Future<void>.value();
    return _preparacaoBuscaGlobal ??= _montarCacheBuscaGlobal();
  }

  Future<void> _abrirBuscaGlobal() async {
    if (!mounted) return;
    if (colecoes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('As coleções ainda não foram carregadas. Aguarde e tente novamente.')),
      );
      return;
    }
    final carregamento = showDialog<void>(
      context: context, barrierDismissible: false,
      builder: (dialogContext) => const PopScope(
        canPop: false,
        child: AlertDialog(content: Row(children: [
          SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 3)),
          SizedBox(width: 16), Expanded(child: Text('Preparando a busca global...')),
        ])),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 16));
    try {
    await _prepararCacheBuscaGlobal();
    if (!mounted) return;
    } catch (e) {
      if (mounted && Navigator.of(context, rootNavigator: true).canPop()) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      await carregamento;
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Não foi possível preparar a busca: $e')));
      return;
    }
    final todasCartas = _cartasBuscaGlobalCache!;
    final categoriasSet = <String>{};
    for (var i = 0; i < todasCartas.length; i++) {
      categoriasSet.add(_categoriaDaCarta(todasCartas[i]));
      if (i > 0 && i % 500 == 0) {
        await Future<void>.delayed(Duration.zero);
        if (!mounted) return;
      }
    }
    final categoriasBusca = categoriasSet.toList()..sort();
    final controller = TextEditingController();
    Timer? debounceBusca;
    var categoriaSelecionada = 'Todos';
    var ordemBusca = 'recentes';
    final preferenciasBusca = await SharedPreferences.getInstance();
    ordemBusca = preferenciasBusca.getString('ordem_busca_global') ?? 'recentes';
    var resultadosAtuais = <Carta>[];

    final nomesPesquisa = <Carta, String>{};
    final numerosPesquisa = <Carta, int>{};
    for (var i = 0; i < todasCartas.length; i++) {
      final carta = todasCartas[i];
      nomesPesquisa[carta] = _normalizarChave(
        _texto(carta.dados, 'name').replaceAll(RegExp(r'\\([^)]*\\)'), ' '),
      );
      numerosPesquisa[carta] = int.tryParse(
        RegExp(r'^\\d+').firstMatch(_texto(carta.dados, 'number'))?.group(0) ?? '',
      ) ?? 999999;
      if (i > 0 && i % 500 == 0) {
        await Future<void>.delayed(Duration.zero);
        if (!mounted) return;
      }
    }
    // A lista de coleções já segue a ordem oficial do catálogo: mais novas primeiro.
    // Usamos o ID da coleção, não o nome, pois nomes do índice podem variar.
    final ordemColecao = <String, int>{
      for (var i = 0; i < colecoes.length; i++)
        colecoes[i].nome.split('_').first: i,
    };

    List<Carta> buscar(String texto) {
      final termo = _normalizarChave(texto);
      if (termo.isEmpty) return <Carta>[];

      const tiposConhecidos = {
        'grass', 'grama', 'planta', 'fire', 'fogo', 'water', 'agua',
        'lightning', 'eletrico', 'electric', 'psychic', 'psiquico',
        'fighting', 'lutador', 'darkness', 'sombrio', 'noturno',
        'metal', 'metalico', 'fairy', 'fada', 'dragon', 'dragao',
        'colorless', 'incolor',
      };
      final ehBuscaTipo = tiposConhecidos.contains(termo);
      final ehBuscaNumero =
          RegExp(r'^\\d+(?:\\s*/\\s*\\d+)?$').hasMatch(texto.trim());

      final nomesEncontrados = <Carta>[];
      if (!ehBuscaTipo && !ehBuscaNumero) {
        for (final carta in todasCartas) {
          if ((nomesPesquisa[carta] ?? '').contains(termo)) {
            nomesEncontrados.add(carta);
          }
        }
      }

      final colecaoEncontrada = !ehBuscaTipo &&
          !ehBuscaNumero &&
          nomesEncontrados.isEmpty &&
          colecoes.any((colecao) =>
              _normalizarChave(colecao.nome).contains(termo));

      final resultados = <Carta>[];
      final candidatos = nomesEncontrados.isNotEmpty
          ? nomesEncontrados
          : (colecaoEncontrada ? todasCartas : todasCartas);

      for (final carta in candidatos) {
        final categoria = _categoriaDaCarta(carta);
        if (categoriaSelecionada != 'Todos' &&
            categoria != categoriaSelecionada) continue;

        if (ehBuscaTipo) {
          if (categoria != 'Pokémon' && categoria != 'Energia') continue;
          if (!_tiposDaCarta(carta).any(
            (tipo) => _tipoCanonico(tipo) == _tipoCanonico(termo),
          )) continue;
        } else if (ehBuscaNumero) {
          final numero = _texto(carta.dados, 'number').trim();
          final numeroDigitado = texto.trim();
          if (_normalizarChave(numero) != termo &&
              !RegExp('^' + RegExp.escape(numeroDigitado) + r'(?:\\s*/|\\s|$)')
                  .hasMatch(numero)) continue;
        } else if (nomesEncontrados.isNotEmpty) {
          // Correspondência exclusivamente com o nome canônico da carta.
          // Descrição, texto de efeito, slug e nome de arquivo não participam.
          if (!(nomesPesquisa[carta] ?? '').contains(termo)) continue;
        } else if (colecaoEncontrada) {
          if (!_normalizarChave(carta.collectionName).contains(termo)) continue;
        } else {
          continue;
        }
        resultados.add(carta);
      }

      resultados.sort((a, b) {
        final indiceA = ordemColecao[a.collectionId] ?? 999999;
        final indiceB = ordemColecao[b.collectionId] ?? 999999;
        final lancamento = ordemBusca == 'recentes'
            ? indiceA.compareTo(indiceB)
            : indiceB.compareTo(indiceA);
        if (lancamento != 0) return lancamento;
        final numero = (numerosPesquisa[a] ?? 999999)
            .compareTo(numerosPesquisa[b] ?? 999999);
        if (numero != 0) return numero;
        return a.nome.toLowerCase().compareTo(b.nome.toLowerCase());
      });
      return resultados;
    }

    Future<void> abrirResultados(
      BuildContext sheetContext,
      List<Carta> resultados,
    ) async {
      final termo = controller.text.trim();
      if (termo.isEmpty || resultados.isEmpty) return;
      // Mantém a pesquisa na pilha para que Voltar retorne ao campo de busca.
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => BuscaGlobalResultadosScreen(
            termo: termo,
            cartas: resultados,
            ordemColecao: ordemColecao,
            ordemInicial: ordemBusca,
          ),
        ),
      );
    }

    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop();
    await carregamento;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, atualizar) {
          final resultados = resultadosAtuais;
          final categorias = categoriasBusca;
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                16, 8, 16,
                MediaQuery.of(sheetContext).viewInsets.bottom + 16,
              ),
              child: SizedBox(
                height: MediaQuery.of(sheetContext).size.height * .82,
                child: Column(children: [
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Pesquisa global de cartas',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: controller,
                    autofocus: true,
                    textInputAction: TextInputAction.search,
                    onChanged: (_) {
                      debounceBusca?.cancel();
                      debounceBusca = Timer(const Duration(milliseconds: 450), () {
                        atualizar(() { resultadosAtuais = buscar(controller.text); });
                      });
                    },
                    onSubmitted: (_) {
                      resultadosAtuais = buscar(controller.text);
                      abrirResultados(sheetContext, resultadosAtuais);
                    },
                    decoration: InputDecoration(
                      hintText: 'Nome, número, Pokémon, tipo ou coleção',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: controller.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Mostrar resultados',
                              icon: const Icon(Icons.arrow_forward),
                              onPressed: () => abrirResultados(sheetContext, resultados),
                            ),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    value: categoriaSelecionada,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Categoria',
                      border: OutlineInputBorder(),
                    ),
                    items: ['Todos', ...categorias]
                        .map((v) => DropdownMenuItem(value: v, child: Text(v)))
                        .toList(),
                    onChanged: (v) => atualizar(() {
                      categoriaSelecionada = v ?? 'Todos';
                      resultadosAtuais = buscar(controller.text);
                    }),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      controller.text.trim().isEmpty
                          ? 'Digite para ver sugestões'
                          : '${resultados.length} cartas encontradas',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Expanded(
                    child: resultados.isEmpty
                        ? Center(
                            child: Text(
                              controller.text.trim().isEmpty
                                  ? 'As sugestões aparecerão aqui.'
                                  : 'Nenhuma carta encontrada.',
                            ),
                          )
                        : ListView.separated(
                            itemCount: resultados.length > 80 ? 80 : resultados.length,
                            separatorBuilder: (_, __) => const Divider(height: 1),
                            itemBuilder: (context, index) {
                              final carta = resultados[index];
                              final numero = _texto(carta.dados, 'number');
                              final tipos = _tiposDaCarta(carta).join(' • ');
                              return ListTile(
                                leading: SizedBox(
                                  width: 48,
                                  height: 64,
                                  child: Image.file(
                                    carta.arquivo,
                                    fit: BoxFit.contain,
                                    errorBuilder: (_, __, ___) =>
                                        const Icon(Icons.broken_image),
                                  ),
                                ),
                                title: Text(
                                  carta.nome,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  '${carta.collectionName}'
                                  '${numero.isEmpty ? '' : ' • $numero'}'
                                  '${tipos.isEmpty ? '' : ' • $tipos'}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onTap: () {
                                  Navigator.pop(sheetContext);
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => CartaDetalheScreen(carta: carta, cartas: resultados.take(80).toList(), initialIndex: index),
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                  ),
                  if (resultados.length > 80)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        'Mostrando 80 sugestões. Pressione Enter para abrir todos os resultados.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  const SizedBox(height: 4),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: resultados.isEmpty
                          ? null
                          : () => abrirResultados(sheetContext, resultados),
                      icon: const Icon(Icons.grid_view),
                      label: const Text('Abrir resultados'),
                    ),
                  ),
                ]),
              ),
            ),
          );
        },
      ),
    );
    debounceBusca?.cancel();
    controller.dispose();
  }

  String _nomePasta(Directory pasta) {
    final caminho = pasta.path.endsWith(Platform.pathSeparator)
        ? pasta.path.substring(0, pasta.path.length - 1)
        : pasta.path;
    return caminho.split(Platform.pathSeparator).last;
  }

  @override
  Widget build(BuildContext context) {
    final selecionada = colecaoSelecionada;
    final cartasExibidas = selecionada?.cartas.where(_cartaPassaFiltros).toList() ?? <Carta>[];
    // Garante a ordem numérica também na lista efetivamente entregue à grade,
    // independentemente da origem/cache usado para carregar a coleção.
    if (selecionada != null) {
      _ordenarCartas(cartasExibidas, porNumeroAbsoluto: true);
    }

    return WillPopScope(
      onWillPop: () async {
        if (colecaoSelecionada != null) {
          setState(() {
            colecaoSelecionada = null;
            filtroTipo = 'Todos';
            filtroRaridade = 'Todas';
            filtroCategoria = 'Todas';
          });
          _restaurarPosicaoCatalogo();
          return false;
        }
        return true;
      },
      child: Scaffold(
      drawer: Drawer(
        child: SafeArea(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              const DrawerHeader(
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: Text('Pokemon TCG Manager',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.collections_bookmark_outlined),
                title: const Text('Coleções'),
                onTap: () => Navigator.pop(context),
              ),
              ListTile(
                leading: const Icon(Icons.emoji_events_outlined),
                title: const Text('Torneios presenciais'),
                subtitle: const Text('Resultados e classificações'),
                onTap: () {
                  Navigator.pop(context);
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const LimitlessTournamentsScreen(),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
      appBar: AppBar(
        title: Text(selecionada == null ? (_bibliotecaJapan ? 'Japan' : 'Internacional') : selecionada.nome),
        bottom: selecionada == null
            ? PreferredSize(
                preferredSize: const Size.fromHeight(48),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment<String>(value: 'Internacional', label: Text('Internacional')),
                      ButtonSegment<String>(value: 'Japan', label: Text('Japan')),
                    ],
                    selected: {_bibliotecaJapan ? 'Japan' : 'Internacional'},
                    onSelectionChanged: (values) {
                      if (values.isNotEmpty) _trocarBiblioteca(values.first);
                    },
                  ),
                ),
              )
            : null,
        actions: [
          IconButton(tooltip: 'Pesquisa global', onPressed: _abrirBuscaGlobal, icon: const Icon(Icons.manage_search)),
          if (selecionada != null)
            PopupMenuButton<String>(
              tooltip: 'Opções da coleção',
              onSelected: (value) {
                if (value == 'logo') _selecionarLogoColecao(selecionada!);
                if (value == 'date') _definirDataLancamento(selecionada!);
              },
              itemBuilder: (context) => [
                PopupMenuItem(value: 'logo', child: Text(selecionada!.logo == null ? 'Adicionar logo' : 'Alterar logo')),
                const PopupMenuItem(value: 'date', child: Text('Definir data de lançamento')),
              ],
            ),
          if (selecionada != null)
            IconButton(tooltip: 'Filtrar cartas', onPressed: _abrirFiltrosColecao, icon: const Icon(Icons.filter_list)),
          ValueListenableBuilder<bool>(
            valueListenable: modoEscuroGlobal,
            builder: (context, escuro, _) => IconButton(
              tooltip: escuro ? 'Ativar modo claro' : 'Ativar modo escuro',
              onPressed: () async {
                final novoTema = !escuro;
                modoEscuroGlobal.value = novoTema;
                final preferencias = await SharedPreferences.getInstance();
                await preferencias.setBool('modo_escuro', novoTema);
              },
              icon: Icon(escuro ? Icons.light_mode : Icons.dark_mode)),
          ),
          IconButton(tooltip: 'Importar coleção', onPressed: importarColecaoManual, icon: const Icon(Icons.create_new_folder_outlined)),
          IconButton(tooltip: 'Atualizar', onPressed: carregarColecoes, icon: const Icon(Icons.refresh)),
        ],
      ),
      floatingActionButton: carregando || erroMsg.isNotEmpty || colecoes.isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: _abrirBuscaColecao,
              icon: const Icon(Icons.search),
              label: const Text('Buscar coleção'),
            ),
      body: carregando || carregandoColecao
          ? const Center(child: CircularProgressIndicator())
          : erroMsg.isNotEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.error_outline, size: 42),
                        const SizedBox(height: 12),
                        Text(erroMsg, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        ElevatedButton(
                          onPressed: carregarColecoes,
                          child: const Text('Tentar novamente'),
                        ),
                      ],
                    ),
                  ),
                )
              : selecionada == null
                  ? GridView.builder(
                      key: const PageStorageKey<String>('catalogo-colecoes'),
                      controller: _catalogoScrollController,
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 2,
                        childAspectRatio: 1.18,
                        crossAxisSpacing: 12,
                        mainAxisSpacing: 12,
                      ),
                      itemCount: colecoes.length,
                      itemBuilder: (context, index) {
                        final item = colecoes[index];
                        return InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () {
                            _catalogoScrollOffset = _catalogoScrollController.hasClients
                                ? _catalogoScrollController.offset
                                : _catalogoScrollOffset;
                            _abrirColecao(item);
                          },
                          child: Card(
                            margin: EdgeInsets.zero,
                            clipBehavior: Clip.antiAlias,
                            child: Stack(
                              children: [
                                Padding(
                                  padding: const EdgeInsets.all(10),
                                  child: Column(
                                    children: [
                                      Expanded(
                                        child: _imagemLogo(item),
                                      ),
                                  const SizedBox(height: 6),
                                  Text(
                                    item.nome.replaceFirst(RegExp(r'^\d+_'), '').replaceAll('_', ' '),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(fontWeight: FontWeight.w600),
                                  ),
                                      Text('${item.totalCartas} cartas',
                                          style: Theme.of(context).textTheme.bodySmall),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    )
                  : selecionada.cartas.isEmpty
                      ? const Center(child: Text('Nenhuma imagem encontrada nesta coleção.'))
                      : cartasExibidas.isEmpty
                          ? const Center(child: Text('Nenhuma carta corresponde aos filtros.'))
                          : Column(children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                                child: Row(children: [
                                  Expanded(child: Text('${cartasExibidas.length} de ${selecionada.cartas.length} cartas')),
                                  TextButton.icon(onPressed: _abrirFiltrosColecao, icon: const Icon(Icons.filter_list), label: const Text('Filtros')),
                                ]),
                              ),
                              Expanded(child: GridView.builder(
                          padding: const EdgeInsets.fromLTRB(1, 1, 1, 96),
                          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            childAspectRatio: 0.70,
                            crossAxisSpacing: 1,
                            mainAxisSpacing: 1,
                          ),
                          itemCount: cartasExibidas.length,
                          itemBuilder: (context, index) {
                            final carta = cartasExibidas[index];
                            return InkWell(
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => CartaDetalheScreen(carta: carta, cartas: cartasExibidas, initialIndex: index),
                                ),
                              ),
                              child: Card(
                                margin: EdgeInsets.zero,
                                clipBehavior: Clip.antiAlias,
                                child: Image.file(
                                  carta.arquivo,
                                  fit: BoxFit.contain,
                                  errorBuilder: (_, __, ___) =>
                                      const Icon(Icons.broken_image, size: 42),
                                ),
                              ),
                            );
                          },
                        )),
                              ]),
    ),
    );
  }
}

class CartasScreen extends StatelessWidget {
  final Colecao colecao;

  const CartasScreen({super.key, required this.colecao});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(colecao.nome)),
      body: colecao.cartas.isEmpty
          ? const Center(child: Text('Nenhuma imagem encontrada nesta coleção.'))
          : GridView.builder(
              padding: const EdgeInsets.all(1),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                childAspectRatio: 0.70,
                crossAxisSpacing: 1,
                mainAxisSpacing: 1,
              ),
              itemCount: colecao.cartas.length,
              itemBuilder: (context, index) {
                final carta = colecao.cartas[index];
                return InkWell(
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => CartaDetalheScreen(carta: carta, cartas: colecao.cartas, initialIndex: index),
                    ),
                  ),
                  child: Card(
                    margin: EdgeInsets.zero,
                    clipBehavior: Clip.antiAlias,
                    child: Image.file(
                      carta.arquivo,
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => Container(
                        width: double.infinity,
                        color: Theme.of(context).colorScheme.surfaceVariant,
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(Icons.image_not_supported_outlined, size: 34),
                            const SizedBox(height: 10),
                            Text(carta.nome, textAlign: TextAlign.center,
                              maxLines: 3, overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleSmall),
                            const SizedBox(height: 6),
                            Text((carta.dados?['number'] ?? '').toString(),
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodySmall),
                            Text(carta.collectionName, textAlign: TextAlign.center,
                              maxLines: 2, overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }
}

class BuscaGlobalResultadosScreen extends StatefulWidget {
  final String termo;
  final List<Carta> cartas;
  final Map<String, int> ordemColecao;
  final String ordemInicial;

  const BuscaGlobalResultadosScreen({
    super.key,
    required this.termo,
    required this.cartas,
    required this.ordemColecao,
    required this.ordemInicial,
  });

  @override
  State<BuscaGlobalResultadosScreen> createState() =>
      _BuscaGlobalResultadosScreenState();
}

class _BuscaGlobalResultadosScreenState
    extends State<BuscaGlobalResultadosScreen> {
  late String ordem;
  late List<Carta> cartasOrdenadas;

  @override
  void initState() {
    super.initState();
    ordem = widget.ordemInicial;
    cartasOrdenadas = List<Carta>.of(widget.cartas);
    _ordenarCartas();
  }

  void _ordenarCartas() {
    cartasOrdenadas.sort((a, b) {
      final indiceA = widget.ordemColecao[a.collectionId] ?? 999999;
      final indiceB = widget.ordemColecao[b.collectionId] ?? 999999;
      final lancamento = ordem == 'recentes'
          ? indiceA.compareTo(indiceB)
          : indiceB.compareTo(indiceA);
      if (lancamento != 0) return lancamento;
      final numeroA = int.tryParse(
        RegExp(r'^\\d+').firstMatch((a.dados?['number']?.toString() ?? ''))?.group(0) ?? '',
      ) ?? 999999;
      final numeroB = int.tryParse(
        RegExp(r'^\\d+').firstMatch((b.dados?['number']?.toString() ?? ''))?.group(0) ?? '',
      ) ?? 999999;
      if (numeroA != numeroB) return numeroA.compareTo(numeroB);
      return a.nome.toLowerCase().compareTo(b.nome.toLowerCase());
    });
  }

  Future<void> _alterarOrdem(String? novaOrdem) async {
    if (novaOrdem == null) return;
    setState(() {
      ordem = novaOrdem;
      _ordenarCartas();
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('ordem_busca_global', novaOrdem);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Resultados da busca'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '"${widget.termo}"',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                Text('${cartasOrdenadas.length} cartas'),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: DropdownButtonFormField<String>(
              value: ordem,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Ordem de exibição',
                border: OutlineInputBorder(),
                contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
              items: const [
                DropdownMenuItem(
                  value: 'recentes',
                  child: Text('Mais recentes primeiro'),
                ),
                DropdownMenuItem(
                  value: 'antigos',
                  child: Text('Mais antigos primeiro'),
                ),
              ],
              onChanged: _alterarOrdem,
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
              itemCount: cartasOrdenadas.length,
              itemBuilder: (context, index) {
                final carta = cartasOrdenadas[index];
                return InkWell(
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => CartaDetalheScreen(carta: carta, cartas: cartasOrdenadas, initialIndex: index),
                    ),
                  ),
                  child: Card(
                    margin: EdgeInsets.zero,
                    clipBehavior: Clip.antiAlias,
                    child: Image.file(
                      carta.arquivo,
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) =>
                          const Icon(Icons.broken_image, size: 42),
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

class CartaDetalheScreen extends StatefulWidget {
  final Carta carta;
  final List<Carta> cartas;
  final int initialIndex;

  const CartaDetalheScreen({
    super.key,
    required this.carta,
    this.cartas = const <Carta>[],
    this.initialIndex = 0,
  });

  @override
  State<CartaDetalheScreen> createState() => _CartaDetalheScreenState();
}

class _CartaDetalheScreenState extends State<CartaDetalheScreen> {
  late final PageController _pageController;
  late final List<Carta> _cartas;
  late int _indiceAtual;

  Carta get carta => _cartas[_indiceAtual];

  @override
  void initState() {
    super.initState();
    _cartas = widget.cartas.isEmpty ? <Carta>[widget.carta] : widget.cartas;
    _indiceAtual = widget.initialIndex.clamp(0, _cartas.length - 1).toInt();
    _pageController = PageController(initialPage: _indiceAtual);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> copiarParaDownload(BuildContext context) async {
    try {
      final pastaDownload = Directory('/sdcard/Download');
      if (!await pastaDownload.exists()) {
        await pastaDownload.create(recursive: true);
      }
      final nomeArquivo = carta.arquivo.uri.pathSegments.last;
      final destino = File('${pastaDownload.path}/$nomeArquivo');
      await carta.arquivo.copy(destino.path);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Carta copiada para Downloads!')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro ao copiar: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(carta.nome, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (_cartas.length > 1)
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text('${_indiceAtual + 1}/${_cartas.length}'),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: PageView.builder(
              controller: _pageController,
              itemCount: _cartas.length,
              onPageChanged: (index) => setState(() => _indiceAtual = index),
              itemBuilder: (context, index) => InteractiveViewer(
                minScale: 0.8,
                maxScale: 5,
                child: Center(
                  child: Image.file(
                    _cartas[index].arquivo,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) =>
                        const Icon(Icons.broken_image, size: 64),
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: ElevatedButton.icon(
              onPressed: () => copiarParaDownload(context),
              icon: const Icon(Icons.download),
              label: const Text('Copiar para Downloads'),
              style: ElevatedButton.styleFrom(
                minimumSize: const Size(double.infinity, 50),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
).firstMatch(partePrincipal);
      if (finalNumerico == null) return null;
      final numero = int.tryParse(finalNumerico.group(1)!);
      return numero != null && numero > 0 ? numero : null;
    }

    // Algumas exportações japonesas gravam number="0" e deixam a numeração
    // real apenas no texto descritivo. Aceita strings, listas e mapas.
    String textoRecursivo(dynamic valor) {
      if (valor == null) return '';
      if (valor is Map) {
        return valor.values.map(textoRecursivo).where((v) => v.isNotEmpty).join(' ');
      }
      if (valor is Iterable) {
        return valor.map(textoRecursivo).where((v) => v.isNotEmpty).join(' ');
      }
      return valor.toString();
    }

    for (final campo in const ['number', 'collectorNumber', 'cardNumber', 'localId']) {
      final numero = extrairNumero(_texto(dados, campo).trim());
      if (numero != null) return numero;
    }

    int? numeroNoTexto(String texto, {bool exigirRotulo = false}) {
      final padrao = exigirRotulo
          ? RegExp(r'card\s*number\s*[:#]?\s*(\d+)\s*/', caseSensitive: false)
          : RegExp(r'(\d+)\s*/\s*\d+');
      final match = padrao.firstMatch(texto);
      if (match == null) return null;
      final numero = int.tryParse(match.group(1)!);
      return numero != null && numero > 0 ? numero : null;
    }

    for (final campo in const ['infoFooter', 'characteristics']) {
      final numero = numeroNoTexto(textoRecursivo(dados?[campo]), exigirRotulo: true);
      if (numero != null) return numero;
    }

    // O título também pode conter a numeração, mas sem o rótulo "Card number".
    final titulo = numeroNoTexto(_texto(dados, 'title'));
    if (titulo != null) return titulo;

    // Fallback para índices antigos que só possuem numberSort.
    final numeroSort = int.tryParse(_texto(dados, 'numberSort').trim());
    if (numeroSort != null && numeroSort > 0) return numeroSort;

    // Último recurso: alguns arquivos locais guardam a numeração apenas no ID.
    final id = _texto(dados, 'id').trim();
    final idMatch = RegExp(r'[-_](\d+)

  Iterable<String> _valoresDeRaridade(dynamic valor) sync* {
    if (valor == null) return;
    if (valor is String || valor is num) {
      yield valor.toString();
      return;
    }
    if (valor is Iterable) {
      for (final item in valor) {
        yield* _valoresDeRaridade(item);
      }
      return;
    }
    if (valor is Map) {
      for (final chave in const [
        'name', 'code', 'value', 'label', 'rarity', 'rarityCode',
        'rarity_code', 'rarityName', 'rarity_name',
      ]) {
        if (valor.containsKey(chave)) {
          yield* _valoresDeRaridade(valor[chave]);
        }
      }
    }
  }

  bool _ehRaridadeARouSuperior(Carta carta) {
    final dados = carta.dados;
    if (dados == null) return false;

    // Os catálogos internacional e japonês podem usar nomes de campo
    // diferentes, e algumas versões armazenam a raridade como objeto/lista.
    const campos = <String>[
      'rarity', 'rarities', 'rarityCode', 'rarity_code',
      'rarityName', 'rarity_name', 'rarityType', 'rarity_type',
      'cardRarity', 'card_rarity', 'rarityLabel', 'rarity_label',
    ];
    final valores = <String>[];
    for (final campo in campos) {
      if (dados.containsKey(campo)) {
        valores.addAll(_valoresDeRaridade(dados[campo]));
      }
    }

    // Exportações do TCG Collector (principalmente as japonesas) guardam
    // a raridade em characteristics/infoFooter como texto:
    // ["Rarity Art Rare (AR)", "Rarity", "Art Rare (AR)"].
    for (final campo in const ['characteristics', 'infoFooter']) {
      if (dados.containsKey(campo)) {
        valores.addAll(_valoresDeRaridade(dados[campo]));
      }
    }

    // Nas páginas internacionais, a exportação antiga registra a raridade
    // apenas no texto corrido: "... Card number 1/168 Rarity Ultra Rare
    // Illustrators ...". Extrai somente o trecho após "Rarity" para evitar
    // falsos positivos causados por palavras do texto de ataques/descrições.
    final textoPagina = dados['textoPagina']?.toString() ?? '';
    if (textoPagina.isNotEmpty) {
      final match = RegExp(
        r'\bRarity\s*[:#-]?\s*(.+?)(?=\s+Illustrators?\b|\s+Pok[eé]dex\b|\s+Card format\b|$)',
        caseSensitive: false,
      ).firstMatch(textoPagina);
      if (match != null) valores.add(match.group(1)!);
    }

    if (valores.isEmpty) return false;

    const siglas = <String>{
      'ar', 'sar', 'sr', 'ur', 'hr', 'chr', 'csr', 'ir', 'sir',
      'rrr',
    };
    const nomes = <String>[
      'art rare',
      'special art rare',
      'character rare',
      'character super rare',
      'illustration rare',
      'special illustration rare',
      'ultra rare',
      'super rare',
      'hyper rare',
      'secret rare',
      'triple rare',
      'ace spec rare',
      'amazing rare',
      'radiant rare',
      'shiny rare',
      'shiny ultra rare',
      'shiny secret rare',
      'rainbow rare',
      'rare rainbow',
      'rare secret',
      'rare shiny',
      'rare ultra',
      'rare holo gx',
      'rare holo v',
      'rare holo vmax',
      'rare holo vstar',
      'rare prime',
      'full art',
    ];

    for (final valor in valores) {
      final normalizada = _normalizarChave(valor);
      final tokens = normalizada.split(' ').where((v) => v.isNotEmpty).toSet();
      if (tokens.any(siglas.contains) || nomes.any(normalizada.contains)) {
        return true;
      }
    }
    return false;
  }

  void _ordenarCartas(List<Carta> cartas, {bool porNumeroAbsoluto = false}) {
    if (porNumeroAbsoluto) {
      // Biblioteca internacional: todas as categorias seguem a numeração
      // impressa da coleção, sem separar Pokémon, Treinadores ou Energias.
      cartas.sort((a, b) {
        final numeroA = _numeroDaColecao(a);
        final numeroB = _numeroDaColecao(b);
        if (numeroA != null && numeroB != null) {
          final comparacao = numeroA.compareTo(numeroB);
          if (comparacao != 0) return comparacao;
        } else if (numeroA != null) {
          return -1;
        } else if (numeroB != null) {
          return 1;
        }

        final nome = _chaveAlfabetica(a).compareTo(_chaveAlfabetica(b));
        if (nome != 0) return nome;
        final slugA = _texto(a.dados, 'slug');
        final slugB = _texto(b.dados, 'slug');
        return slugA.compareTo(slugB);
      });
      return;
    }

    // Mantém intacta a organização atual da biblioteca japonesa.
    int grupo(Carta carta) {
      final categoria = _categoriaDaCarta(carta);
      if (categoria == 'Pokémon') return 0;
      if (categoria == 'Treinador / não identificado') return 1;
      if (categoria == 'Energia') return 2;
      return 3;
    }

    cartas.sort((a, b) {
      final raridadeA = _ehRaridadeARouSuperior(a) ? 1 : 0;
      final raridadeB = _ehRaridadeARouSuperior(b) ? 1 : 0;
      if (raridadeA != raridadeB) return raridadeA.compareTo(raridadeB);

      final ga = grupo(a), gb = grupo(b);
      if (ga != gb) return ga.compareTo(gb);

      if (ga == 0) {
        final tipo = _ordemTipoPokemon(a).compareTo(_ordemTipoPokemon(b));
        if (tipo != 0) return tipo;
        final numeroA = _numeroDaColecao(a);
        final numeroB = _numeroDaColecao(b);
        if (numeroA != null && numeroB != null) {
          final numero = numeroA.compareTo(numeroB);
          if (numero != 0) return numero;
        } else if (numeroA != null) {
          return -1;
        } else if (numeroB != null) {
          return 1;
        }
        final nome = _chaveAlfabetica(a).compareTo(_chaveAlfabetica(b));
        if (nome != 0) return nome;
      } else if (ga == 1) {
        final sub = _ordemTreinador(a).compareTo(_ordemTreinador(b));
        if (sub != 0) return sub;
        final nome = _chaveAlfabetica(a).compareTo(_chaveAlfabetica(b));
        if (nome != 0) return nome;
      } else if (ga == 2) {
        final basicaA = _ehEnergiaBasica(a) ? 0 : 1;
        final basicaB = _ehEnergiaBasica(b) ? 0 : 1;
        if (basicaA != basicaB) return basicaA.compareTo(basicaB);
        if (basicaA == 0) {
          final tipo = _ordemEnergia(a).compareTo(_ordemEnergia(b));
          if (tipo != 0) return tipo;
        }
        final nome = _chaveAlfabetica(a).compareTo(_chaveAlfabetica(b));
        if (nome != 0) return nome;
      }

      final slugA = _texto(a.dados, 'slug');
      final slugB = _texto(b.dados, 'slug');
      return slugA.compareTo(slugB);
    });
  }
  String _nomeExibicao(Colecao item) =>
      item.nome.replaceFirst(RegExp(r'^\\d+_'), '').replaceAll('_', ' ');

  Future<void> _abrirBuscaColecao() async {
    if (colecoes.isEmpty) return;
    final controller = TextEditingController();
    final selecionada = await showModalBottomSheet<Colecao>(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, atualizarBusca) {
          final termo = controller.text.trim().toLowerCase();
          final resultados = colecoes.where((item) {
            final id = item.nome.split('_').first;
            return termo.isEmpty || _nomeExibicao(item).toLowerCase().contains(termo) ||
                id.contains(termo) || (item.ano ?? '').contains(termo) ||
                item.nome.toLowerCase().contains(termo);
          }).toList();
          return SafeArea(child: Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, MediaQuery.of(sheetContext).viewInsets.bottom + 16),
            child: SizedBox(height: MediaQuery.of(sheetContext).size.height * 0.72,
              child: Column(children: [
                const Align(alignment: Alignment.centerLeft, child: Text('Buscar coleção', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600))),
                const SizedBox(height: 12),
                TextField(controller: controller, autofocus: true, onChanged: (_) => atualizarBusca(() {}),
                  decoration: InputDecoration(hintText: 'Nome, ID ou ano (ex.: 151, 2023)', prefixIcon: const Icon(Icons.search),
                    suffixIcon: controller.text.isEmpty ? null : IconButton(icon: const Icon(Icons.clear), onPressed: () { controller.clear(); atualizarBusca(() {}); }),
                    border: const OutlineInputBorder())),
                const SizedBox(height: 8),
                Align(alignment: Alignment.centerLeft, child: Text('${resultados.length} coleções encontradas', style: Theme.of(context).textTheme.bodySmall)),
                const SizedBox(height: 4),
                Expanded(child: resultados.isEmpty ? const Center(child: Text('Nenhuma coleção corresponde à busca.')) :
                  ListView.separated(itemCount: resultados.length, separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final item = resultados[index]; final id = item.nome.split('_').first;
                      return ListTile(leading: SizedBox(width: 52, height: 52, child: _imagemLogo(item)),
                        title: Text(_nomeExibicao(item), maxLines: 2, overflow: TextOverflow.ellipsis),
                        subtitle: Text('ID $id${item.ano == null ? '' : ' • ${item.ano}'} • ${item.totalCartas} cartas'),
                        onTap: () => Navigator.pop(sheetContext, item));
                    })),
              ]),
            ),
          ));
        },
      ),
    );
    controller.dispose();
    if (selecionada != null && mounted) {
      _catalogoScrollOffset = _catalogoScrollController.hasClients
          ? _catalogoScrollController.offset
          : _catalogoScrollOffset;
      await _abrirColecao(selecionada);
    }
  }


  String _texto(Map<String, dynamic>? dados, String chave) => (dados?[chave] ?? '').toString();

  List<String> _tiposDaCarta(Carta carta) {
    final value = carta.dados?['types'];
    if (value is List && value.isNotEmpty) {
      final tipos = value.map((item) => item.toString().trim())
          .where((item) => item.isNotEmpty).toList();
      if (tipos.isEmpty) return <String>[];

      // Nestas quatro expansões o primeiro ícone é sempre o logo da coleção,
      // não o tipo impresso da carta. O segundo ícone é o tipo do Pokémon.
      if (const {'1153', '1130', '1121', '1118'}.contains(carta.collectionId)) {
        return tipos.length > 1 ? <String>[tipos[1]] : <String>[];
      }
      return <String>[tipos.first];
    }
    final energy = _texto(carta.dados, 'energyType').trim();
    return energy.isEmpty ? <String>[] : <String>[energy];
  }

  String _tipoCanonico(String valor) {
    final normalizado = _normalizarChave(valor);
    const aliases = {
      'grama': 'grass', 'planta': 'grass',
      'fogo': 'fire', 'agua': 'water',
      'eletrico': 'lightning', 'raios': 'lightning',
      'psiquico': 'psychic', 'lutador': 'fighting',
      'sombrio': 'darkness', 'noturno': 'darkness',
      'metalico': 'metal', 'metal': 'metal',
      'fada': 'fairy', 'dragao': 'dragon', 'incolor': 'colorless',
    };
    return aliases[normalizado] ?? normalizado;
  }

  String _categoriaDaCarta(Carta carta) {
    final dados = carta.dados ?? const <String, dynamic>{};

    // IDs e faixas impressas das cartas nas expansões cujo índice antigo
    // capturou o logo da coleção como tipo e "Trainer/Stadium" como categoria.
    // A numeração separa inequivocamente Pokémon, Treinadores e Energias.
    final numero = int.tryParse(
      _texto(dados, 'number').split('/').first.trim(),
    ) ?? int.tryParse(_texto(dados, 'numberSort'));
    final idColecao = carta.collectionId.isNotEmpty
        ? carta.collectionId
        : _texto(dados, 'collectionId');
    if (numero != null) {
      const treinadores = <String, Set<int>>{
        '1153': {113, 114, 115, 116},
        '1130': {72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83},
        '1121': {87, 88, 89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99, 100, 101, 102},
        '1118': {82, 83, 84, 85, 86, 87, 88},
      };
      const energias = <String, Set<int>>{
        '1153': {117, 118},
        '1130': {84, 85, 86, 87, 88, 89},
        '1121': {103},
      };
      if (energias[idColecao]?.contains(numero) ?? false) return 'Energia';
      if (treinadores[idColecao]?.contains(numero) ?? false) {
        return 'Treinador / não identificado';
      }
      if (treinadores.containsKey(idColecao)) return 'Pokémon';
    }

    final supertype = _normalizarChave(_texto(dados, 'supertype'));
    final energyType = _texto(dados, 'energyType').trim();
    final energyCategory = _texto(dados, 'energyCategory').trim();
    final nome = _normalizarChave(
      _texto(dados, 'name').trim().isNotEmpty ? _texto(dados, 'name') : carta.nome,
    );
    final types = dados['types'];
    final temTipo = types is List &&
        types.any((item) => item.toString().trim().isNotEmpty);

    // Alguns índices antigos marcaram todas as cartas como Trainer/Stadium.
    // Neles, Pokémon e Energias ainda conservam o tipo impresso; use esses
    // sinais para corrigir a categoria sem reclassificar Trainers sem tipo.
    final pareceEnergia = energyType.isNotEmpty || energyCategory.isNotEmpty ||
        nome.endsWith(' energy') || nome.endsWith(' energia');
    if (supertype == 'energy' || supertype == 'energia' || pareceEnergia) {
      return 'Energia';
    }
    if (supertype == 'pokemon' || supertype == 'pokémon') return 'Pokémon';
    if ((supertype == 'trainer' || supertype == 'treinador') && temTipo) {
      return 'Pokémon';
    }
    if (supertype == 'trainer' || supertype == 'treinador') {
      return 'Treinador / não identificado';
    }

    final stage = _normalizarChave(_texto(dados, 'stage'));
    const estagiosPokemon = {
      'basic', 'stage 1', 'stage 2', 'vmax', 'vstar',
      'level up', 'break', 'legend', 'v union', 'restored',
    };
    final temEvolucaoPokemon = _texto(dados, 'evolvesFrom').trim().isNotEmpty;
    if (temTipo || estagiosPokemon.contains(stage) || temEvolucaoPokemon) {
      return 'Pokémon';
    }
    return 'Treinador / não identificado';
  }
  String _raridadeDaCarta(Carta carta) {
    final value = carta.dados?['rarity'] ?? carta.dados?['rarities'];
    if (value is List) return value.map((e) => e.toString()).join(', ');
    return (value ?? '').toString();
  }

  bool _cartaPassaFiltros(Carta carta) {
    final tipoOk = filtroTipo == 'Todos' || _tiposDaCarta(carta).any((t) => _tipoCanonico(t) == _tipoCanonico(filtroTipo));
    final raridade = _raridadeDaCarta(carta);
    final raridadeOk = filtroRaridade == 'Todas' || (raridade.isNotEmpty && raridade == filtroRaridade);
    final categoriaOk = filtroCategoria == 'Todas' || _categoriaDaCarta(carta) == filtroCategoria;
    return tipoOk && raridadeOk && categoriaOk;
  }

  Future<void> _abrirFiltrosColecao() async {
    final cartas = colecaoSelecionada?.cartas ?? <Carta>[];
    final tipos = <String>{};
    final raridades = <String>{};
    final categorias = <String>{};
    for (final carta in cartas) {
      tipos.addAll(_tiposDaCarta(carta));
      final raridade = _raridadeDaCarta(carta);
      if (raridade.isNotEmpty) raridades.add(raridade);
      categorias.add(_categoriaDaCarta(carta));
    }
    final tiposOrdenados = tipos.toList()..sort();
    final raridadesOrdenadas = raridades.toList()..sort();
    final categoriasOrdenadas = categorias.toList()..sort();
    var tipo = tipos.contains(filtroTipo) ? filtroTipo : 'Todos';
    var raridade = raridades.contains(filtroRaridade) ? filtroRaridade : 'Todas';
    var categoria = categorias.contains(filtroCategoria) ? filtroCategoria : 'Todas';
    await showModalBottomSheet<void>(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, atualizar) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('Filtros da coleção', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: tipo, isExpanded: true,
                decoration: const InputDecoration(labelText: 'Tipo', border: OutlineInputBorder()),
                items: ['Todos', ...tiposOrdenados].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
                onChanged: (v) => atualizar(() => tipo = v ?? 'Todos'),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: raridade, isExpanded: true,
                decoration: const InputDecoration(labelText: 'Raridade', border: OutlineInputBorder()),
                items: ['Todas', ...raridadesOrdenadas].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
                onChanged: raridades.isEmpty ? null : (v) => atualizar(() => raridade = v ?? 'Todas'),
              ),
              if (raridades.isEmpty)
                const Padding(padding: EdgeInsets.only(top: 4), child: Text('O índice atual não possui dados de raridade; esse filtro será ativado quando o campo estiver disponível.', style: TextStyle(fontSize: 12))),
              const SizedBox(height: 12),
              if (categorias.length == 1 && categorias.first == 'Trainer • Stadium')
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: Text('A categoria do índice está inconsistente: todas as cartas aparecem como Trainer • Stadium. O filtro será confiável após corrigirmos esses metadados.', style: TextStyle(fontSize: 12)),
                ),
              DropdownButtonFormField<String>(
                value: categoria, isExpanded: true,
                decoration: const InputDecoration(labelText: 'Categoria', border: OutlineInputBorder()),
                items: ['Todas', ...categoriasOrdenadas].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
                onChanged: (v) => atualizar(() => categoria = v ?? 'Todas'),
              ),
              const SizedBox(height: 16),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: () {
                  setState(() { filtroTipo = 'Todos'; filtroRaridade = 'Todas'; filtroCategoria = 'Todas'; });
                  Navigator.pop(sheetContext);
                }, child: const Text('Limpar'))),
                const SizedBox(width: 12),
                Expanded(child: FilledButton(onPressed: () {
                  setState(() { filtroTipo = tipo; filtroRaridade = raridade; filtroCategoria = categoria; });
                  Navigator.pop(sheetContext);
                }, child: const Text('Aplicar filtros'))),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Future<void>? _preparacaoBuscaGlobal;

  Future<void> _montarCacheBuscaGlobal() async {
    final modoAtual = _bibliotecaJapan ? 'jp' : 'int';
    if (_bibliotecaJapan) {
      final cartasJapan = <Carta>[];
      for (final colecao in colecoes) {
        await Future<void>.delayed(Duration.zero);
        if (!mounted || !_bibliotecaJapan) return;
        cartasJapan.addAll(await _carregarCartasDaColecao(colecao));
      }
      if (_bibliotecaJapan) {
        _cartasBuscaGlobalCache = cartasJapan;
        _modoCartasBuscaGlobalCache = modoAtual;
      }
      return;
    }
    final indiceCompleto = await _carregarIndiceCartas();
    if (_cartasBuscaGlobalCache == null) {
    final colecoesPorId = <String, Colecao>{
      for (final colecao in colecoes) colecao.nome.split('_').first: colecao,
    };
    // O cache de coleções só contém imagens das coleções já abertas.
    // Para a busca global, indexamos os arquivos reais de todas as pastas.
    final imagensPorChave = <String, File>{};
    final imagensPorSlug = <String, File>{};
    for (final colecao in colecoes) {
      // Cede um frame entre coleções para manter o indicador e os toques responsivos.
      await Future<void>.delayed(Duration.zero);
      if (!mounted) return;
      final id = colecao.nome.split('_').first;
      await for (final item in colecao.pasta.list(recursive: true, followLinks: false)) {
        if (item is! File) continue;
        final nomeArquivo = item.uri.pathSegments.isNotEmpty ? item.uri.pathSegments.last : item.path.split(Platform.pathSeparator).last;
        final ponto = nomeArquivo.lastIndexOf('.');
        final ext = ponto >= 0 ? nomeArquivo.substring(ponto).toLowerCase() : '';
        if (!extensoesImagem.contains(ext)) continue;
        final chaveArquivo = id + '|' + _normalizarChave(nomeArquivo);
        imagensPorChave[chaveArquivo] = item;
        final slugLocal = _slugDoArquivoLocal(nomeArquivo);
        if (slugLocal.isNotEmpty) {
          final chaveSlug = id + '|' + _normalizarChave(slugLocal);
          imagensPorChave[chaveSlug] = item;
          imagensPorSlug[chaveSlug] = item;
        }
      }
    }
    final cartasPreparadas = <Carta>[];
    for (final entry in indiceCompleto.entries) {
      final dados = entry.value;
      final id = _texto(dados, 'collectionId');
      final arquivo = _arquivoDaCarta(dados);
      if (id.isEmpty) continue;
      final imagem = arquivo.isEmpty
          ? null
          : imagensPorChave['$id|${_normalizarChave(arquivo)}'];
      final colecao = colecoesPorId[id];
      final nome = _texto(dados, 'name').trim();
      final slug = _texto(dados, 'slug').trim();
      final identificadorVisual = arquivo.isNotEmpty
          ? arquivo
          : (slug.isNotEmpty ? slug : 'carta_sem_imagem');
      final nomeColecao = _texto(dados, 'collectionName').trim();
      cartasPreparadas.add(Carta(
        nome: nome.isNotEmpty ? nome : (slug.isNotEmpty ? slug : identificadorVisual),
        arquivo: imagem ?? File('/__tcg_missing_image__/$identificadorVisual'),
        dados: dados,
        collectionName: nomeColecao.isNotEmpty
            ? nomeColecao
            : (colecao?.nome.replaceFirst(RegExp(r'^\\d+_'), '').replaceAll('_', ' ') ?? ''),
        collectionId: id,
      ));
    }
    // Inclui também imagens locais que ainda não possuem registro no índice.
    final chavesIndexadas = <String>{};
    for (final carta in cartasPreparadas) {
      final slug = _texto(carta.dados, 'slug').trim();
      final arquivo = _arquivoDaCarta(carta.dados);
      final identificador = slug.isNotEmpty ? slug : _slugDoArquivoLocal(arquivo);
      if (identificador.isNotEmpty) chavesIndexadas.add(carta.collectionId + '|' + _normalizarChave(identificador));
    }
    for (final entry in imagensPorSlug.entries) {
      if (chavesIndexadas.contains(entry.key)) continue;
      final separador = entry.key.indexOf('|');
      if (separador <= 0) continue;
      final id = entry.key.substring(0, separador);
      final slug = entry.key.substring(separador + 1);
      final colecao = colecoesPorId[id];
      if (colecao == null) continue;
      final nomeColecao = colecao.nome.replaceFirst(RegExp(r'^\\d+_'), '').replaceAll('_', ' ');
      final nome = _nomeLegivelDoSlug(slug);
      final partes = slug.split('-');
      final numero = partes.length >= 2 ? int.tryParse(partes[partes.length - 2]) : null;
      final total = partes.isNotEmpty ? int.tryParse(partes.last) : null;
      final dados = <String, dynamic>{
        'collectionId': id, 'collectionName': nomeColecao, 'slug': slug,
        'file': entry.value.uri.pathSegments.last, 'name': nome,
        'number': numero == null ? '' : numero.toString().padLeft(3, '0') + '/' + (total?.toString() ?? ''),
        'numberSort': numero, 'supertype': 'Unknown', 'types': <String>[], 'needsReview': true,
      };
      cartasPreparadas.add(Carta(nome: nome.isEmpty ? slug : nome, arquivo: entry.value, dados: dados, collectionName: nomeColecao, collectionId: id));
    }
    if ((_bibliotecaJapan ? 'jp' : 'int') == modoAtual) {
      _cartasBuscaGlobalCache = cartasPreparadas;
      _modoCartasBuscaGlobalCache = modoAtual;
    }
    }
  }

  Future<void> _prepararCacheBuscaGlobal() {
    final modoAtual = _bibliotecaJapan ? 'jp' : 'int';
    if (_modoCartasBuscaGlobalCache != modoAtual) {
      _cartasBuscaGlobalCache = null;
      _preparacaoBuscaGlobal = null;
      _modoCartasBuscaGlobalCache = modoAtual;
    }
    if (_cartasBuscaGlobalCache != null) return Future<void>.value();
    return _preparacaoBuscaGlobal ??= _montarCacheBuscaGlobal();
  }

  Future<void> _abrirBuscaGlobal() async {
    if (!mounted) return;
    if (colecoes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('As coleções ainda não foram carregadas. Aguarde e tente novamente.')),
      );
      return;
    }
    final carregamento = showDialog<void>(
      context: context, barrierDismissible: false,
      builder: (dialogContext) => const PopScope(
        canPop: false,
        child: AlertDialog(content: Row(children: [
          SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 3)),
          SizedBox(width: 16), Expanded(child: Text('Preparando a busca global...')),
        ])),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 16));
    try {
    await _prepararCacheBuscaGlobal();
    if (!mounted) return;
    } catch (e) {
      if (mounted && Navigator.of(context, rootNavigator: true).canPop()) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      await carregamento;
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Não foi possível preparar a busca: $e')));
      return;
    }
    final todasCartas = _cartasBuscaGlobalCache!;
    final categoriasSet = <String>{};
    for (var i = 0; i < todasCartas.length; i++) {
      categoriasSet.add(_categoriaDaCarta(todasCartas[i]));
      if (i > 0 && i % 500 == 0) {
        await Future<void>.delayed(Duration.zero);
        if (!mounted) return;
      }
    }
    final categoriasBusca = categoriasSet.toList()..sort();
    final controller = TextEditingController();
    Timer? debounceBusca;
    var categoriaSelecionada = 'Todos';
    var ordemBusca = 'recentes';
    final preferenciasBusca = await SharedPreferences.getInstance();
    ordemBusca = preferenciasBusca.getString('ordem_busca_global') ?? 'recentes';
    var resultadosAtuais = <Carta>[];

    final nomesPesquisa = <Carta, String>{};
    final numerosPesquisa = <Carta, int>{};
    for (var i = 0; i < todasCartas.length; i++) {
      final carta = todasCartas[i];
      nomesPesquisa[carta] = _normalizarChave(
        _texto(carta.dados, 'name').replaceAll(RegExp(r'\\([^)]*\\)'), ' '),
      );
      numerosPesquisa[carta] = int.tryParse(
        RegExp(r'^\\d+').firstMatch(_texto(carta.dados, 'number'))?.group(0) ?? '',
      ) ?? 999999;
      if (i > 0 && i % 500 == 0) {
        await Future<void>.delayed(Duration.zero);
        if (!mounted) return;
      }
    }
    // A lista de coleções já segue a ordem oficial do catálogo: mais novas primeiro.
    // Usamos o ID da coleção, não o nome, pois nomes do índice podem variar.
    final ordemColecao = <String, int>{
      for (var i = 0; i < colecoes.length; i++)
        colecoes[i].nome.split('_').first: i,
    };

    List<Carta> buscar(String texto) {
      final termo = _normalizarChave(texto);
      if (termo.isEmpty) return <Carta>[];

      const tiposConhecidos = {
        'grass', 'grama', 'planta', 'fire', 'fogo', 'water', 'agua',
        'lightning', 'eletrico', 'electric', 'psychic', 'psiquico',
        'fighting', 'lutador', 'darkness', 'sombrio', 'noturno',
        'metal', 'metalico', 'fairy', 'fada', 'dragon', 'dragao',
        'colorless', 'incolor',
      };
      final ehBuscaTipo = tiposConhecidos.contains(termo);
      final ehBuscaNumero =
          RegExp(r'^\\d+(?:\\s*/\\s*\\d+)?$').hasMatch(texto.trim());

      final nomesEncontrados = <Carta>[];
      if (!ehBuscaTipo && !ehBuscaNumero) {
        for (final carta in todasCartas) {
          if ((nomesPesquisa[carta] ?? '').contains(termo)) {
            nomesEncontrados.add(carta);
          }
        }
      }

      final colecaoEncontrada = !ehBuscaTipo &&
          !ehBuscaNumero &&
          nomesEncontrados.isEmpty &&
          colecoes.any((colecao) =>
              _normalizarChave(colecao.nome).contains(termo));

      final resultados = <Carta>[];
      final candidatos = nomesEncontrados.isNotEmpty
          ? nomesEncontrados
          : (colecaoEncontrada ? todasCartas : todasCartas);

      for (final carta in candidatos) {
        final categoria = _categoriaDaCarta(carta);
        if (categoriaSelecionada != 'Todos' &&
            categoria != categoriaSelecionada) continue;

        if (ehBuscaTipo) {
          if (categoria != 'Pokémon' && categoria != 'Energia') continue;
          if (!_tiposDaCarta(carta).any(
            (tipo) => _tipoCanonico(tipo) == _tipoCanonico(termo),
          )) continue;
        } else if (ehBuscaNumero) {
          final numero = _texto(carta.dados, 'number').trim();
          final numeroDigitado = texto.trim();
          if (_normalizarChave(numero) != termo &&
              !RegExp('^' + RegExp.escape(numeroDigitado) + r'(?:\\s*/|\\s|$)')
                  .hasMatch(numero)) continue;
        } else if (nomesEncontrados.isNotEmpty) {
          // Correspondência exclusivamente com o nome canônico da carta.
          // Descrição, texto de efeito, slug e nome de arquivo não participam.
          if (!(nomesPesquisa[carta] ?? '').contains(termo)) continue;
        } else if (colecaoEncontrada) {
          if (!_normalizarChave(carta.collectionName).contains(termo)) continue;
        } else {
          continue;
        }
        resultados.add(carta);
      }

      resultados.sort((a, b) {
        final indiceA = ordemColecao[a.collectionId] ?? 999999;
        final indiceB = ordemColecao[b.collectionId] ?? 999999;
        final lancamento = ordemBusca == 'recentes'
            ? indiceA.compareTo(indiceB)
            : indiceB.compareTo(indiceA);
        if (lancamento != 0) return lancamento;
        final numero = (numerosPesquisa[a] ?? 999999)
            .compareTo(numerosPesquisa[b] ?? 999999);
        if (numero != 0) return numero;
        return a.nome.toLowerCase().compareTo(b.nome.toLowerCase());
      });
      return resultados;
    }

    Future<void> abrirResultados(
      BuildContext sheetContext,
      List<Carta> resultados,
    ) async {
      final termo = controller.text.trim();
      if (termo.isEmpty || resultados.isEmpty) return;
      // Mantém a pesquisa na pilha para que Voltar retorne ao campo de busca.
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => BuscaGlobalResultadosScreen(
            termo: termo,
            cartas: resultados,
            ordemColecao: ordemColecao,
            ordemInicial: ordemBusca,
          ),
        ),
      );
    }

    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop();
    await carregamento;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, atualizar) {
          final resultados = resultadosAtuais;
          final categorias = categoriasBusca;
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                16, 8, 16,
                MediaQuery.of(sheetContext).viewInsets.bottom + 16,
              ),
              child: SizedBox(
                height: MediaQuery.of(sheetContext).size.height * .82,
                child: Column(children: [
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Pesquisa global de cartas',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: controller,
                    autofocus: true,
                    textInputAction: TextInputAction.search,
                    onChanged: (_) {
                      debounceBusca?.cancel();
                      debounceBusca = Timer(const Duration(milliseconds: 450), () {
                        atualizar(() { resultadosAtuais = buscar(controller.text); });
                      });
                    },
                    onSubmitted: (_) {
                      resultadosAtuais = buscar(controller.text);
                      abrirResultados(sheetContext, resultadosAtuais);
                    },
                    decoration: InputDecoration(
                      hintText: 'Nome, número, Pokémon, tipo ou coleção',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: controller.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Mostrar resultados',
                              icon: const Icon(Icons.arrow_forward),
                              onPressed: () => abrirResultados(sheetContext, resultados),
                            ),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    value: categoriaSelecionada,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Categoria',
                      border: OutlineInputBorder(),
                    ),
                    items: ['Todos', ...categorias]
                        .map((v) => DropdownMenuItem(value: v, child: Text(v)))
                        .toList(),
                    onChanged: (v) => atualizar(() {
                      categoriaSelecionada = v ?? 'Todos';
                      resultadosAtuais = buscar(controller.text);
                    }),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      controller.text.trim().isEmpty
                          ? 'Digite para ver sugestões'
                          : '${resultados.length} cartas encontradas',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Expanded(
                    child: resultados.isEmpty
                        ? Center(
                            child: Text(
                              controller.text.trim().isEmpty
                                  ? 'As sugestões aparecerão aqui.'
                                  : 'Nenhuma carta encontrada.',
                            ),
                          )
                        : ListView.separated(
                            itemCount: resultados.length > 80 ? 80 : resultados.length,
                            separatorBuilder: (_, __) => const Divider(height: 1),
                            itemBuilder: (context, index) {
                              final carta = resultados[index];
                              final numero = _texto(carta.dados, 'number');
                              final tipos = _tiposDaCarta(carta).join(' • ');
                              return ListTile(
                                leading: SizedBox(
                                  width: 48,
                                  height: 64,
                                  child: Image.file(
                                    carta.arquivo,
                                    fit: BoxFit.contain,
                                    errorBuilder: (_, __, ___) =>
                                        const Icon(Icons.broken_image),
                                  ),
                                ),
                                title: Text(
                                  carta.nome,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  '${carta.collectionName}'
                                  '${numero.isEmpty ? '' : ' • $numero'}'
                                  '${tipos.isEmpty ? '' : ' • $tipos'}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onTap: () {
                                  Navigator.pop(sheetContext);
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => CartaDetalheScreen(carta: carta, cartas: resultados.take(80).toList(), initialIndex: index),
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                  ),
                  if (resultados.length > 80)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        'Mostrando 80 sugestões. Pressione Enter para abrir todos os resultados.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  const SizedBox(height: 4),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: resultados.isEmpty
                          ? null
                          : () => abrirResultados(sheetContext, resultados),
                      icon: const Icon(Icons.grid_view),
                      label: const Text('Abrir resultados'),
                    ),
                  ),
                ]),
              ),
            ),
          );
        },
      ),
    );
    debounceBusca?.cancel();
    controller.dispose();
  }

  String _nomePasta(Directory pasta) {
    final caminho = pasta.path.endsWith(Platform.pathSeparator)
        ? pasta.path.substring(0, pasta.path.length - 1)
        : pasta.path;
    return caminho.split(Platform.pathSeparator).last;
  }

  @override
  Widget build(BuildContext context) {
    final selecionada = colecaoSelecionada;
    final cartasExibidas = selecionada?.cartas.where(_cartaPassaFiltros).toList() ?? <Carta>[];
    // Garante a ordem numérica também na lista efetivamente entregue à grade,
    // independentemente da origem/cache usado para carregar a coleção.
    if (selecionada != null) {
      _ordenarCartas(cartasExibidas, porNumeroAbsoluto: true);
    }

    return WillPopScope(
      onWillPop: () async {
        if (colecaoSelecionada != null) {
          setState(() {
            colecaoSelecionada = null;
            filtroTipo = 'Todos';
            filtroRaridade = 'Todas';
            filtroCategoria = 'Todas';
          });
          _restaurarPosicaoCatalogo();
          return false;
        }
        return true;
      },
      child: Scaffold(
      drawer: Drawer(
        child: SafeArea(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              const DrawerHeader(
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: Text('Pokemon TCG Manager',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.collections_bookmark_outlined),
                title: const Text('Coleções'),
                onTap: () => Navigator.pop(context),
              ),
              ListTile(
                leading: const Icon(Icons.emoji_events_outlined),
                title: const Text('Torneios presenciais'),
                subtitle: const Text('Resultados e classificações'),
                onTap: () {
                  Navigator.pop(context);
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const LimitlessTournamentsScreen(),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
      appBar: AppBar(
        title: Text(selecionada == null ? (_bibliotecaJapan ? 'Japan' : 'Internacional') : selecionada.nome),
        bottom: selecionada == null
            ? PreferredSize(
                preferredSize: const Size.fromHeight(48),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment<String>(value: 'Internacional', label: Text('Internacional')),
                      ButtonSegment<String>(value: 'Japan', label: Text('Japan')),
                    ],
                    selected: {_bibliotecaJapan ? 'Japan' : 'Internacional'},
                    onSelectionChanged: (values) {
                      if (values.isNotEmpty) _trocarBiblioteca(values.first);
                    },
                  ),
                ),
              )
            : null,
        actions: [
          IconButton(tooltip: 'Pesquisa global', onPressed: _abrirBuscaGlobal, icon: const Icon(Icons.manage_search)),
          if (selecionada != null)
            PopupMenuButton<String>(
              tooltip: 'Opções da coleção',
              onSelected: (value) {
                if (value == 'logo') _selecionarLogoColecao(selecionada!);
                if (value == 'date') _definirDataLancamento(selecionada!);
              },
              itemBuilder: (context) => [
                PopupMenuItem(value: 'logo', child: Text(selecionada!.logo == null ? 'Adicionar logo' : 'Alterar logo')),
                const PopupMenuItem(value: 'date', child: Text('Definir data de lançamento')),
              ],
            ),
          if (selecionada != null)
            IconButton(tooltip: 'Filtrar cartas', onPressed: _abrirFiltrosColecao, icon: const Icon(Icons.filter_list)),
          ValueListenableBuilder<bool>(
            valueListenable: modoEscuroGlobal,
            builder: (context, escuro, _) => IconButton(
              tooltip: escuro ? 'Ativar modo claro' : 'Ativar modo escuro',
              onPressed: () async {
                final novoTema = !escuro;
                modoEscuroGlobal.value = novoTema;
                final preferencias = await SharedPreferences.getInstance();
                await preferencias.setBool('modo_escuro', novoTema);
              },
              icon: Icon(escuro ? Icons.light_mode : Icons.dark_mode)),
          ),
          IconButton(tooltip: 'Importar coleção', onPressed: importarColecaoManual, icon: const Icon(Icons.create_new_folder_outlined)),
          IconButton(tooltip: 'Atualizar', onPressed: carregarColecoes, icon: const Icon(Icons.refresh)),
        ],
      ),
      floatingActionButton: carregando || erroMsg.isNotEmpty || colecoes.isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: _abrirBuscaColecao,
              icon: const Icon(Icons.search),
              label: const Text('Buscar coleção'),
            ),
      body: carregando || carregandoColecao
          ? const Center(child: CircularProgressIndicator())
          : erroMsg.isNotEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.error_outline, size: 42),
                        const SizedBox(height: 12),
                        Text(erroMsg, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        ElevatedButton(
                          onPressed: carregarColecoes,
                          child: const Text('Tentar novamente'),
                        ),
                      ],
                    ),
                  ),
                )
              : selecionada == null
                  ? GridView.builder(
                      key: const PageStorageKey<String>('catalogo-colecoes'),
                      controller: _catalogoScrollController,
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 2,
                        childAspectRatio: 1.18,
                        crossAxisSpacing: 12,
                        mainAxisSpacing: 12,
                      ),
                      itemCount: colecoes.length,
                      itemBuilder: (context, index) {
                        final item = colecoes[index];
                        return InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () {
                            _catalogoScrollOffset = _catalogoScrollController.hasClients
                                ? _catalogoScrollController.offset
                                : _catalogoScrollOffset;
                            _abrirColecao(item);
                          },
                          child: Card(
                            margin: EdgeInsets.zero,
                            clipBehavior: Clip.antiAlias,
                            child: Stack(
                              children: [
                                Padding(
                                  padding: const EdgeInsets.all(10),
                                  child: Column(
                                    children: [
                                      Expanded(
                                        child: _imagemLogo(item),
                                      ),
                                  const SizedBox(height: 6),
                                  Text(
                                    item.nome.replaceFirst(RegExp(r'^\d+_'), '').replaceAll('_', ' '),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(fontWeight: FontWeight.w600),
                                  ),
                                      Text('${item.totalCartas} cartas',
                                          style: Theme.of(context).textTheme.bodySmall),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    )
                  : selecionada.cartas.isEmpty
                      ? const Center(child: Text('Nenhuma imagem encontrada nesta coleção.'))
                      : cartasExibidas.isEmpty
                          ? const Center(child: Text('Nenhuma carta corresponde aos filtros.'))
                          : Column(children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                                child: Row(children: [
                                  Expanded(child: Text('${cartasExibidas.length} de ${selecionada.cartas.length} cartas')),
                                  TextButton.icon(onPressed: _abrirFiltrosColecao, icon: const Icon(Icons.filter_list), label: const Text('Filtros')),
                                ]),
                              ),
                              Expanded(child: GridView.builder(
                          padding: const EdgeInsets.fromLTRB(1, 1, 1, 96),
                          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            childAspectRatio: 0.70,
                            crossAxisSpacing: 1,
                            mainAxisSpacing: 1,
                          ),
                          itemCount: cartasExibidas.length,
                          itemBuilder: (context, index) {
                            final carta = cartasExibidas[index];
                            return InkWell(
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => CartaDetalheScreen(carta: carta, cartas: cartasExibidas, initialIndex: index),
                                ),
                              ),
                              child: Card(
                                margin: EdgeInsets.zero,
                                clipBehavior: Clip.antiAlias,
                                child: Image.file(
                                  carta.arquivo,
                                  fit: BoxFit.contain,
                                  errorBuilder: (_, __, ___) =>
                                      const Icon(Icons.broken_image, size: 42),
                                ),
                              ),
                            );
                          },
                        )),
                              ]),
    ),
    );
  }
}

class CartasScreen extends StatelessWidget {
  final Colecao colecao;

  const CartasScreen({super.key, required this.colecao});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(colecao.nome)),
      body: colecao.cartas.isEmpty
          ? const Center(child: Text('Nenhuma imagem encontrada nesta coleção.'))
          : GridView.builder(
              padding: const EdgeInsets.all(1),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                childAspectRatio: 0.70,
                crossAxisSpacing: 1,
                mainAxisSpacing: 1,
              ),
              itemCount: colecao.cartas.length,
              itemBuilder: (context, index) {
                final carta = colecao.cartas[index];
                return InkWell(
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => CartaDetalheScreen(carta: carta, cartas: colecao.cartas, initialIndex: index),
                    ),
                  ),
                  child: Card(
                    margin: EdgeInsets.zero,
                    clipBehavior: Clip.antiAlias,
                    child: Image.file(
                      carta.arquivo,
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => Container(
                        width: double.infinity,
                        color: Theme.of(context).colorScheme.surfaceVariant,
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(Icons.image_not_supported_outlined, size: 34),
                            const SizedBox(height: 10),
                            Text(carta.nome, textAlign: TextAlign.center,
                              maxLines: 3, overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleSmall),
                            const SizedBox(height: 6),
                            Text((carta.dados?['number'] ?? '').toString(),
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodySmall),
                            Text(carta.collectionName, textAlign: TextAlign.center,
                              maxLines: 2, overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }
}

class BuscaGlobalResultadosScreen extends StatefulWidget {
  final String termo;
  final List<Carta> cartas;
  final Map<String, int> ordemColecao;
  final String ordemInicial;

  const BuscaGlobalResultadosScreen({
    super.key,
    required this.termo,
    required this.cartas,
    required this.ordemColecao,
    required this.ordemInicial,
  });

  @override
  State<BuscaGlobalResultadosScreen> createState() =>
      _BuscaGlobalResultadosScreenState();
}

class _BuscaGlobalResultadosScreenState
    extends State<BuscaGlobalResultadosScreen> {
  late String ordem;
  late List<Carta> cartasOrdenadas;

  @override
  void initState() {
    super.initState();
    ordem = widget.ordemInicial;
    cartasOrdenadas = List<Carta>.of(widget.cartas);
    _ordenarCartas();
  }

  void _ordenarCartas() {
    cartasOrdenadas.sort((a, b) {
      final indiceA = widget.ordemColecao[a.collectionId] ?? 999999;
      final indiceB = widget.ordemColecao[b.collectionId] ?? 999999;
      final lancamento = ordem == 'recentes'
          ? indiceA.compareTo(indiceB)
          : indiceB.compareTo(indiceA);
      if (lancamento != 0) return lancamento;
      final numeroA = int.tryParse(
        RegExp(r'^\\d+').firstMatch((a.dados?['number']?.toString() ?? ''))?.group(0) ?? '',
      ) ?? 999999;
      final numeroB = int.tryParse(
        RegExp(r'^\\d+').firstMatch((b.dados?['number']?.toString() ?? ''))?.group(0) ?? '',
      ) ?? 999999;
      if (numeroA != numeroB) return numeroA.compareTo(numeroB);
      return a.nome.toLowerCase().compareTo(b.nome.toLowerCase());
    });
  }

  Future<void> _alterarOrdem(String? novaOrdem) async {
    if (novaOrdem == null) return;
    setState(() {
      ordem = novaOrdem;
      _ordenarCartas();
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('ordem_busca_global', novaOrdem);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Resultados da busca'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '"${widget.termo}"',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                Text('${cartasOrdenadas.length} cartas'),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: DropdownButtonFormField<String>(
              value: ordem,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Ordem de exibição',
                border: OutlineInputBorder(),
                contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
              items: const [
                DropdownMenuItem(
                  value: 'recentes',
                  child: Text('Mais recentes primeiro'),
                ),
                DropdownMenuItem(
                  value: 'antigos',
                  child: Text('Mais antigos primeiro'),
                ),
              ],
              onChanged: _alterarOrdem,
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
              itemCount: cartasOrdenadas.length,
              itemBuilder: (context, index) {
                final carta = cartasOrdenadas[index];
                return InkWell(
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => CartaDetalheScreen(carta: carta, cartas: cartasOrdenadas, initialIndex: index),
                    ),
                  ),
                  child: Card(
                    margin: EdgeInsets.zero,
                    clipBehavior: Clip.antiAlias,
                    child: Image.file(
                      carta.arquivo,
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) =>
                          const Icon(Icons.broken_image, size: 42),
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

class CartaDetalheScreen extends StatefulWidget {
  final Carta carta;
  final List<Carta> cartas;
  final int initialIndex;

  const CartaDetalheScreen({
    super.key,
    required this.carta,
    this.cartas = const <Carta>[],
    this.initialIndex = 0,
  });

  @override
  State<CartaDetalheScreen> createState() => _CartaDetalheScreenState();
}

class _CartaDetalheScreenState extends State<CartaDetalheScreen> {
  late final PageController _pageController;
  late final List<Carta> _cartas;
  late int _indiceAtual;

  Carta get carta => _cartas[_indiceAtual];

  @override
  void initState() {
    super.initState();
    _cartas = widget.cartas.isEmpty ? <Carta>[widget.carta] : widget.cartas;
    _indiceAtual = widget.initialIndex.clamp(0, _cartas.length - 1).toInt();
    _pageController = PageController(initialPage: _indiceAtual);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> copiarParaDownload(BuildContext context) async {
    try {
      final pastaDownload = Directory('/sdcard/Download');
      if (!await pastaDownload.exists()) {
        await pastaDownload.create(recursive: true);
      }
      final nomeArquivo = carta.arquivo.uri.pathSegments.last;
      final destino = File('${pastaDownload.path}/$nomeArquivo');
      await carta.arquivo.copy(destino.path);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Carta copiada para Downloads!')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro ao copiar: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(carta.nome, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (_cartas.length > 1)
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text('${_indiceAtual + 1}/${_cartas.length}'),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: PageView.builder(
              controller: _pageController,
              itemCount: _cartas.length,
              onPageChanged: (index) => setState(() => _indiceAtual = index),
              itemBuilder: (context, index) => InteractiveViewer(
                minScale: 0.8,
                maxScale: 5,
                child: Center(
                  child: Image.file(
                    _cartas[index].arquivo,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) =>
                        const Icon(Icons.broken_image, size: 64),
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: ElevatedButton.icon(
              onPressed: () => copiarParaDownload(context),
              icon: const Icon(Icons.download),
              label: const Text('Copiar para Downloads'),
              style: ElevatedButton.styleFrom(
                minimumSize: const Size(double.infinity, 50),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
).firstMatch(id);
    final numeroId = idMatch == null ? null : int.tryParse(idMatch.group(1)!);
    return numeroId != null && numeroId > 0 ? numeroId : null;
  }

  Iterable<String> _valoresDeRaridade(dynamic valor) sync* {
    if (valor == null) return;
    if (valor is String || valor is num) {
      yield valor.toString();
      return;
    }
    if (valor is Iterable) {
      for (final item in valor) {
        yield* _valoresDeRaridade(item);
      }
      return;
    }
    if (valor is Map) {
      for (final chave in const [
        'name', 'code', 'value', 'label', 'rarity', 'rarityCode',
        'rarity_code', 'rarityName', 'rarity_name',
      ]) {
        if (valor.containsKey(chave)) {
          yield* _valoresDeRaridade(valor[chave]);
        }
      }
    }
  }

  bool _ehRaridadeARouSuperior(Carta carta) {
    final dados = carta.dados;
    if (dados == null) return false;

    // Os catálogos internacional e japonês podem usar nomes de campo
    // diferentes, e algumas versões armazenam a raridade como objeto/lista.
    const campos = <String>[
      'rarity', 'rarities', 'rarityCode', 'rarity_code',
      'rarityName', 'rarity_name', 'rarityType', 'rarity_type',
      'cardRarity', 'card_rarity', 'rarityLabel', 'rarity_label',
    ];
    final valores = <String>[];
    for (final campo in campos) {
      if (dados.containsKey(campo)) {
        valores.addAll(_valoresDeRaridade(dados[campo]));
      }
    }

    // Exportações do TCG Collector (principalmente as japonesas) guardam
    // a raridade em characteristics/infoFooter como texto:
    // ["Rarity Art Rare (AR)", "Rarity", "Art Rare (AR)"].
    for (final campo in const ['characteristics', 'infoFooter']) {
      if (dados.containsKey(campo)) {
        valores.addAll(_valoresDeRaridade(dados[campo]));
      }
    }

    // Nas páginas internacionais, a exportação antiga registra a raridade
    // apenas no texto corrido: "... Card number 1/168 Rarity Ultra Rare
    // Illustrators ...". Extrai somente o trecho após "Rarity" para evitar
    // falsos positivos causados por palavras do texto de ataques/descrições.
    final textoPagina = dados['textoPagina']?.toString() ?? '';
    if (textoPagina.isNotEmpty) {
      final match = RegExp(
        r'\bRarity\s*[:#-]?\s*(.+?)(?=\s+Illustrators?\b|\s+Pok[eé]dex\b|\s+Card format\b|$)',
        caseSensitive: false,
      ).firstMatch(textoPagina);
      if (match != null) valores.add(match.group(1)!);
    }

    if (valores.isEmpty) return false;

    const siglas = <String>{
      'ar', 'sar', 'sr', 'ur', 'hr', 'chr', 'csr', 'ir', 'sir',
      'rrr',
    };
    const nomes = <String>[
      'art rare',
      'special art rare',
      'character rare',
      'character super rare',
      'illustration rare',
      'special illustration rare',
      'ultra rare',
      'super rare',
      'hyper rare',
      'secret rare',
      'triple rare',
      'ace spec rare',
      'amazing rare',
      'radiant rare',
      'shiny rare',
      'shiny ultra rare',
      'shiny secret rare',
      'rainbow rare',
      'rare rainbow',
      'rare secret',
      'rare shiny',
      'rare ultra',
      'rare holo gx',
      'rare holo v',
      'rare holo vmax',
      'rare holo vstar',
      'rare prime',
      'full art',
    ];

    for (final valor in valores) {
      final normalizada = _normalizarChave(valor);
      final tokens = normalizada.split(' ').where((v) => v.isNotEmpty).toSet();
      if (tokens.any(siglas.contains) || nomes.any(normalizada.contains)) {
        return true;
      }
    }
    return false;
  }

  void _ordenarCartas(List<Carta> cartas, {bool porNumeroAbsoluto = false}) {
    if (porNumeroAbsoluto) {
      // Biblioteca internacional: todas as categorias seguem a numeração
      // impressa da coleção, sem separar Pokémon, Treinadores ou Energias.
      cartas.sort((a, b) {
        final numeroA = _numeroDaColecao(a);
        final numeroB = _numeroDaColecao(b);
        if (numeroA != null && numeroB != null) {
          final comparacao = numeroA.compareTo(numeroB);
          if (comparacao != 0) return comparacao;
        } else if (numeroA != null) {
          return -1;
        } else if (numeroB != null) {
          return 1;
        }

        final nome = _chaveAlfabetica(a).compareTo(_chaveAlfabetica(b));
        if (nome != 0) return nome;
        final slugA = _texto(a.dados, 'slug');
        final slugB = _texto(b.dados, 'slug');
        return slugA.compareTo(slugB);
      });
      return;
    }

    // Mantém intacta a organização atual da biblioteca japonesa.
    int grupo(Carta carta) {
      final categoria = _categoriaDaCarta(carta);
      if (categoria == 'Pokémon') return 0;
      if (categoria == 'Treinador / não identificado') return 1;
      if (categoria == 'Energia') return 2;
      return 3;
    }

    cartas.sort((a, b) {
      final raridadeA = _ehRaridadeARouSuperior(a) ? 1 : 0;
      final raridadeB = _ehRaridadeARouSuperior(b) ? 1 : 0;
      if (raridadeA != raridadeB) return raridadeA.compareTo(raridadeB);

      final ga = grupo(a), gb = grupo(b);
      if (ga != gb) return ga.compareTo(gb);

      if (ga == 0) {
        final tipo = _ordemTipoPokemon(a).compareTo(_ordemTipoPokemon(b));
        if (tipo != 0) return tipo;
        final numeroA = _numeroDaColecao(a);
        final numeroB = _numeroDaColecao(b);
        if (numeroA != null && numeroB != null) {
          final numero = numeroA.compareTo(numeroB);
          if (numero != 0) return numero;
        } else if (numeroA != null) {
          return -1;
        } else if (numeroB != null) {
          return 1;
        }
        final nome = _chaveAlfabetica(a).compareTo(_chaveAlfabetica(b));
        if (nome != 0) return nome;
      } else if (ga == 1) {
        final sub = _ordemTreinador(a).compareTo(_ordemTreinador(b));
        if (sub != 0) return sub;
        final nome = _chaveAlfabetica(a).compareTo(_chaveAlfabetica(b));
        if (nome != 0) return nome;
      } else if (ga == 2) {
        final basicaA = _ehEnergiaBasica(a) ? 0 : 1;
        final basicaB = _ehEnergiaBasica(b) ? 0 : 1;
        if (basicaA != basicaB) return basicaA.compareTo(basicaB);
        if (basicaA == 0) {
          final tipo = _ordemEnergia(a).compareTo(_ordemEnergia(b));
          if (tipo != 0) return tipo;
        }
        final nome = _chaveAlfabetica(a).compareTo(_chaveAlfabetica(b));
        if (nome != 0) return nome;
      }

      final slugA = _texto(a.dados, 'slug');
      final slugB = _texto(b.dados, 'slug');
      return slugA.compareTo(slugB);
    });
  }
  String _nomeExibicao(Colecao item) =>
      item.nome.replaceFirst(RegExp(r'^\\d+_'), '').replaceAll('_', ' ');

  Future<void> _abrirBuscaColecao() async {
    if (colecoes.isEmpty) return;
    final controller = TextEditingController();
    final selecionada = await showModalBottomSheet<Colecao>(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, atualizarBusca) {
          final termo = controller.text.trim().toLowerCase();
          final resultados = colecoes.where((item) {
            final id = item.nome.split('_').first;
            return termo.isEmpty || _nomeExibicao(item).toLowerCase().contains(termo) ||
                id.contains(termo) || (item.ano ?? '').contains(termo) ||
                item.nome.toLowerCase().contains(termo);
          }).toList();
          return SafeArea(child: Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, MediaQuery.of(sheetContext).viewInsets.bottom + 16),
            child: SizedBox(height: MediaQuery.of(sheetContext).size.height * 0.72,
              child: Column(children: [
                const Align(alignment: Alignment.centerLeft, child: Text('Buscar coleção', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600))),
                const SizedBox(height: 12),
                TextField(controller: controller, autofocus: true, onChanged: (_) => atualizarBusca(() {}),
                  decoration: InputDecoration(hintText: 'Nome, ID ou ano (ex.: 151, 2023)', prefixIcon: const Icon(Icons.search),
                    suffixIcon: controller.text.isEmpty ? null : IconButton(icon: const Icon(Icons.clear), onPressed: () { controller.clear(); atualizarBusca(() {}); }),
                    border: const OutlineInputBorder())),
                const SizedBox(height: 8),
                Align(alignment: Alignment.centerLeft, child: Text('${resultados.length} coleções encontradas', style: Theme.of(context).textTheme.bodySmall)),
                const SizedBox(height: 4),
                Expanded(child: resultados.isEmpty ? const Center(child: Text('Nenhuma coleção corresponde à busca.')) :
                  ListView.separated(itemCount: resultados.length, separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final item = resultados[index]; final id = item.nome.split('_').first;
                      return ListTile(leading: SizedBox(width: 52, height: 52, child: _imagemLogo(item)),
                        title: Text(_nomeExibicao(item), maxLines: 2, overflow: TextOverflow.ellipsis),
                        subtitle: Text('ID $id${item.ano == null ? '' : ' • ${item.ano}'} • ${item.totalCartas} cartas'),
                        onTap: () => Navigator.pop(sheetContext, item));
                    })),
              ]),
            ),
          ));
        },
      ),
    );
    controller.dispose();
    if (selecionada != null && mounted) {
      _catalogoScrollOffset = _catalogoScrollController.hasClients
          ? _catalogoScrollController.offset
          : _catalogoScrollOffset;
      await _abrirColecao(selecionada);
    }
  }


  String _texto(Map<String, dynamic>? dados, String chave) => (dados?[chave] ?? '').toString();

  List<String> _tiposDaCarta(Carta carta) {
    final value = carta.dados?['types'];
    if (value is List && value.isNotEmpty) {
      final tipos = value.map((item) => item.toString().trim())
          .where((item) => item.isNotEmpty).toList();
      if (tipos.isEmpty) return <String>[];

      // Nestas quatro expansões o primeiro ícone é sempre o logo da coleção,
      // não o tipo impresso da carta. O segundo ícone é o tipo do Pokémon.
      if (const {'1153', '1130', '1121', '1118'}.contains(carta.collectionId)) {
        return tipos.length > 1 ? <String>[tipos[1]] : <String>[];
      }
      return <String>[tipos.first];
    }
    final energy = _texto(carta.dados, 'energyType').trim();
    return energy.isEmpty ? <String>[] : <String>[energy];
  }

  String _tipoCanonico(String valor) {
    final normalizado = _normalizarChave(valor);
    const aliases = {
      'grama': 'grass', 'planta': 'grass',
      'fogo': 'fire', 'agua': 'water',
      'eletrico': 'lightning', 'raios': 'lightning',
      'psiquico': 'psychic', 'lutador': 'fighting',
      'sombrio': 'darkness', 'noturno': 'darkness',
      'metalico': 'metal', 'metal': 'metal',
      'fada': 'fairy', 'dragao': 'dragon', 'incolor': 'colorless',
    };
    return aliases[normalizado] ?? normalizado;
  }

  String _categoriaDaCarta(Carta carta) {
    final dados = carta.dados ?? const <String, dynamic>{};

    // IDs e faixas impressas das cartas nas expansões cujo índice antigo
    // capturou o logo da coleção como tipo e "Trainer/Stadium" como categoria.
    // A numeração separa inequivocamente Pokémon, Treinadores e Energias.
    final numero = int.tryParse(
      _texto(dados, 'number').split('/').first.trim(),
    ) ?? int.tryParse(_texto(dados, 'numberSort'));
    final idColecao = carta.collectionId.isNotEmpty
        ? carta.collectionId
        : _texto(dados, 'collectionId');
    if (numero != null) {
      const treinadores = <String, Set<int>>{
        '1153': {113, 114, 115, 116},
        '1130': {72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83},
        '1121': {87, 88, 89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99, 100, 101, 102},
        '1118': {82, 83, 84, 85, 86, 87, 88},
      };
      const energias = <String, Set<int>>{
        '1153': {117, 118},
        '1130': {84, 85, 86, 87, 88, 89},
        '1121': {103},
      };
      if (energias[idColecao]?.contains(numero) ?? false) return 'Energia';
      if (treinadores[idColecao]?.contains(numero) ?? false) {
        return 'Treinador / não identificado';
      }
      if (treinadores.containsKey(idColecao)) return 'Pokémon';
    }

    final supertype = _normalizarChave(_texto(dados, 'supertype'));
    final energyType = _texto(dados, 'energyType').trim();
    final energyCategory = _texto(dados, 'energyCategory').trim();
    final nome = _normalizarChave(
      _texto(dados, 'name').trim().isNotEmpty ? _texto(dados, 'name') : carta.nome,
    );
    final types = dados['types'];
    final temTipo = types is List &&
        types.any((item) => item.toString().trim().isNotEmpty);

    // Alguns índices antigos marcaram todas as cartas como Trainer/Stadium.
    // Neles, Pokémon e Energias ainda conservam o tipo impresso; use esses
    // sinais para corrigir a categoria sem reclassificar Trainers sem tipo.
    final pareceEnergia = energyType.isNotEmpty || energyCategory.isNotEmpty ||
        nome.endsWith(' energy') || nome.endsWith(' energia');
    if (supertype == 'energy' || supertype == 'energia' || pareceEnergia) {
      return 'Energia';
    }
    if (supertype == 'pokemon' || supertype == 'pokémon') return 'Pokémon';
    if ((supertype == 'trainer' || supertype == 'treinador') && temTipo) {
      return 'Pokémon';
    }
    if (supertype == 'trainer' || supertype == 'treinador') {
      return 'Treinador / não identificado';
    }

    final stage = _normalizarChave(_texto(dados, 'stage'));
    const estagiosPokemon = {
      'basic', 'stage 1', 'stage 2', 'vmax', 'vstar',
      'level up', 'break', 'legend', 'v union', 'restored',
    };
    final temEvolucaoPokemon = _texto(dados, 'evolvesFrom').trim().isNotEmpty;
    if (temTipo || estagiosPokemon.contains(stage) || temEvolucaoPokemon) {
      return 'Pokémon';
    }
    return 'Treinador / não identificado';
  }
  String _raridadeDaCarta(Carta carta) {
    final value = carta.dados?['rarity'] ?? carta.dados?['rarities'];
    if (value is List) return value.map((e) => e.toString()).join(', ');
    return (value ?? '').toString();
  }

  bool _cartaPassaFiltros(Carta carta) {
    final tipoOk = filtroTipo == 'Todos' || _tiposDaCarta(carta).any((t) => _tipoCanonico(t) == _tipoCanonico(filtroTipo));
    final raridade = _raridadeDaCarta(carta);
    final raridadeOk = filtroRaridade == 'Todas' || (raridade.isNotEmpty && raridade == filtroRaridade);
    final categoriaOk = filtroCategoria == 'Todas' || _categoriaDaCarta(carta) == filtroCategoria;
    return tipoOk && raridadeOk && categoriaOk;
  }

  Future<void> _abrirFiltrosColecao() async {
    final cartas = colecaoSelecionada?.cartas ?? <Carta>[];
    final tipos = <String>{};
    final raridades = <String>{};
    final categorias = <String>{};
    for (final carta in cartas) {
      tipos.addAll(_tiposDaCarta(carta));
      final raridade = _raridadeDaCarta(carta);
      if (raridade.isNotEmpty) raridades.add(raridade);
      categorias.add(_categoriaDaCarta(carta));
    }
    final tiposOrdenados = tipos.toList()..sort();
    final raridadesOrdenadas = raridades.toList()..sort();
    final categoriasOrdenadas = categorias.toList()..sort();
    var tipo = tipos.contains(filtroTipo) ? filtroTipo : 'Todos';
    var raridade = raridades.contains(filtroRaridade) ? filtroRaridade : 'Todas';
    var categoria = categorias.contains(filtroCategoria) ? filtroCategoria : 'Todas';
    await showModalBottomSheet<void>(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, atualizar) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('Filtros da coleção', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: tipo, isExpanded: true,
                decoration: const InputDecoration(labelText: 'Tipo', border: OutlineInputBorder()),
                items: ['Todos', ...tiposOrdenados].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
                onChanged: (v) => atualizar(() => tipo = v ?? 'Todos'),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: raridade, isExpanded: true,
                decoration: const InputDecoration(labelText: 'Raridade', border: OutlineInputBorder()),
                items: ['Todas', ...raridadesOrdenadas].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
                onChanged: raridades.isEmpty ? null : (v) => atualizar(() => raridade = v ?? 'Todas'),
              ),
              if (raridades.isEmpty)
                const Padding(padding: EdgeInsets.only(top: 4), child: Text('O índice atual não possui dados de raridade; esse filtro será ativado quando o campo estiver disponível.', style: TextStyle(fontSize: 12))),
              const SizedBox(height: 12),
              if (categorias.length == 1 && categorias.first == 'Trainer • Stadium')
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: Text('A categoria do índice está inconsistente: todas as cartas aparecem como Trainer • Stadium. O filtro será confiável após corrigirmos esses metadados.', style: TextStyle(fontSize: 12)),
                ),
              DropdownButtonFormField<String>(
                value: categoria, isExpanded: true,
                decoration: const InputDecoration(labelText: 'Categoria', border: OutlineInputBorder()),
                items: ['Todas', ...categoriasOrdenadas].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
                onChanged: (v) => atualizar(() => categoria = v ?? 'Todas'),
              ),
              const SizedBox(height: 16),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: () {
                  setState(() { filtroTipo = 'Todos'; filtroRaridade = 'Todas'; filtroCategoria = 'Todas'; });
                  Navigator.pop(sheetContext);
                }, child: const Text('Limpar'))),
                const SizedBox(width: 12),
                Expanded(child: FilledButton(onPressed: () {
                  setState(() { filtroTipo = tipo; filtroRaridade = raridade; filtroCategoria = categoria; });
                  Navigator.pop(sheetContext);
                }, child: const Text('Aplicar filtros'))),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Future<void>? _preparacaoBuscaGlobal;

  Future<void> _montarCacheBuscaGlobal() async {
    final modoAtual = _bibliotecaJapan ? 'jp' : 'int';
    if (_bibliotecaJapan) {
      final cartasJapan = <Carta>[];
      for (final colecao in colecoes) {
        await Future<void>.delayed(Duration.zero);
        if (!mounted || !_bibliotecaJapan) return;
        cartasJapan.addAll(await _carregarCartasDaColecao(colecao));
      }
      if (_bibliotecaJapan) {
        _cartasBuscaGlobalCache = cartasJapan;
        _modoCartasBuscaGlobalCache = modoAtual;
      }
      return;
    }
    final indiceCompleto = await _carregarIndiceCartas();
    if (_cartasBuscaGlobalCache == null) {
    final colecoesPorId = <String, Colecao>{
      for (final colecao in colecoes) colecao.nome.split('_').first: colecao,
    };
    // O cache de coleções só contém imagens das coleções já abertas.
    // Para a busca global, indexamos os arquivos reais de todas as pastas.
    final imagensPorChave = <String, File>{};
    final imagensPorSlug = <String, File>{};
    for (final colecao in colecoes) {
      // Cede um frame entre coleções para manter o indicador e os toques responsivos.
      await Future<void>.delayed(Duration.zero);
      if (!mounted) return;
      final id = colecao.nome.split('_').first;
      await for (final item in colecao.pasta.list(recursive: true, followLinks: false)) {
        if (item is! File) continue;
        final nomeArquivo = item.uri.pathSegments.isNotEmpty ? item.uri.pathSegments.last : item.path.split(Platform.pathSeparator).last;
        final ponto = nomeArquivo.lastIndexOf('.');
        final ext = ponto >= 0 ? nomeArquivo.substring(ponto).toLowerCase() : '';
        if (!extensoesImagem.contains(ext)) continue;
        final chaveArquivo = id + '|' + _normalizarChave(nomeArquivo);
        imagensPorChave[chaveArquivo] = item;
        final slugLocal = _slugDoArquivoLocal(nomeArquivo);
        if (slugLocal.isNotEmpty) {
          final chaveSlug = id + '|' + _normalizarChave(slugLocal);
          imagensPorChave[chaveSlug] = item;
          imagensPorSlug[chaveSlug] = item;
        }
      }
    }
    final cartasPreparadas = <Carta>[];
    for (final entry in indiceCompleto.entries) {
      final dados = entry.value;
      final id = _texto(dados, 'collectionId');
      final arquivo = _arquivoDaCarta(dados);
      if (id.isEmpty) continue;
      final imagem = arquivo.isEmpty
          ? null
          : imagensPorChave['$id|${_normalizarChave(arquivo)}'];
      final colecao = colecoesPorId[id];
      final nome = _texto(dados, 'name').trim();
      final slug = _texto(dados, 'slug').trim();
      final identificadorVisual = arquivo.isNotEmpty
          ? arquivo
          : (slug.isNotEmpty ? slug : 'carta_sem_imagem');
      final nomeColecao = _texto(dados, 'collectionName').trim();
      cartasPreparadas.add(Carta(
        nome: nome.isNotEmpty ? nome : (slug.isNotEmpty ? slug : identificadorVisual),
        arquivo: imagem ?? File('/__tcg_missing_image__/$identificadorVisual'),
        dados: dados,
        collectionName: nomeColecao.isNotEmpty
            ? nomeColecao
            : (colecao?.nome.replaceFirst(RegExp(r'^\\d+_'), '').replaceAll('_', ' ') ?? ''),
        collectionId: id,
      ));
    }
    // Inclui também imagens locais que ainda não possuem registro no índice.
    final chavesIndexadas = <String>{};
    for (final carta in cartasPreparadas) {
      final slug = _texto(carta.dados, 'slug').trim();
      final arquivo = _arquivoDaCarta(carta.dados);
      final identificador = slug.isNotEmpty ? slug : _slugDoArquivoLocal(arquivo);
      if (identificador.isNotEmpty) chavesIndexadas.add(carta.collectionId + '|' + _normalizarChave(identificador));
    }
    for (final entry in imagensPorSlug.entries) {
      if (chavesIndexadas.contains(entry.key)) continue;
      final separador = entry.key.indexOf('|');
      if (separador <= 0) continue;
      final id = entry.key.substring(0, separador);
      final slug = entry.key.substring(separador + 1);
      final colecao = colecoesPorId[id];
      if (colecao == null) continue;
      final nomeColecao = colecao.nome.replaceFirst(RegExp(r'^\\d+_'), '').replaceAll('_', ' ');
      final nome = _nomeLegivelDoSlug(slug);
      final partes = slug.split('-');
      final numero = partes.length >= 2 ? int.tryParse(partes[partes.length - 2]) : null;
      final total = partes.isNotEmpty ? int.tryParse(partes.last) : null;
      final dados = <String, dynamic>{
        'collectionId': id, 'collectionName': nomeColecao, 'slug': slug,
        'file': entry.value.uri.pathSegments.last, 'name': nome,
        'number': numero == null ? '' : numero.toString().padLeft(3, '0') + '/' + (total?.toString() ?? ''),
        'numberSort': numero, 'supertype': 'Unknown', 'types': <String>[], 'needsReview': true,
      };
      cartasPreparadas.add(Carta(nome: nome.isEmpty ? slug : nome, arquivo: entry.value, dados: dados, collectionName: nomeColecao, collectionId: id));
    }
    if ((_bibliotecaJapan ? 'jp' : 'int') == modoAtual) {
      _cartasBuscaGlobalCache = cartasPreparadas;
      _modoCartasBuscaGlobalCache = modoAtual;
    }
    }
  }

  Future<void> _prepararCacheBuscaGlobal() {
    final modoAtual = _bibliotecaJapan ? 'jp' : 'int';
    if (_modoCartasBuscaGlobalCache != modoAtual) {
      _cartasBuscaGlobalCache = null;
      _preparacaoBuscaGlobal = null;
      _modoCartasBuscaGlobalCache = modoAtual;
    }
    if (_cartasBuscaGlobalCache != null) return Future<void>.value();
    return _preparacaoBuscaGlobal ??= _montarCacheBuscaGlobal();
  }

  Future<void> _abrirBuscaGlobal() async {
    if (!mounted) return;
    if (colecoes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('As coleções ainda não foram carregadas. Aguarde e tente novamente.')),
      );
      return;
    }
    final carregamento = showDialog<void>(
      context: context, barrierDismissible: false,
      builder: (dialogContext) => const PopScope(
        canPop: false,
        child: AlertDialog(content: Row(children: [
          SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 3)),
          SizedBox(width: 16), Expanded(child: Text('Preparando a busca global...')),
        ])),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 16));
    try {
    await _prepararCacheBuscaGlobal();
    if (!mounted) return;
    } catch (e) {
      if (mounted && Navigator.of(context, rootNavigator: true).canPop()) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      await carregamento;
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Não foi possível preparar a busca: $e')));
      return;
    }
    final todasCartas = _cartasBuscaGlobalCache!;
    final categoriasSet = <String>{};
    for (var i = 0; i < todasCartas.length; i++) {
      categoriasSet.add(_categoriaDaCarta(todasCartas[i]));
      if (i > 0 && i % 500 == 0) {
        await Future<void>.delayed(Duration.zero);
        if (!mounted) return;
      }
    }
    final categoriasBusca = categoriasSet.toList()..sort();
    final controller = TextEditingController();
    Timer? debounceBusca;
    var categoriaSelecionada = 'Todos';
    var ordemBusca = 'recentes';
    final preferenciasBusca = await SharedPreferences.getInstance();
    ordemBusca = preferenciasBusca.getString('ordem_busca_global') ?? 'recentes';
    var resultadosAtuais = <Carta>[];

    final nomesPesquisa = <Carta, String>{};
    final numerosPesquisa = <Carta, int>{};
    for (var i = 0; i < todasCartas.length; i++) {
      final carta = todasCartas[i];
      nomesPesquisa[carta] = _normalizarChave(
        _texto(carta.dados, 'name').replaceAll(RegExp(r'\\([^)]*\\)'), ' '),
      );
      numerosPesquisa[carta] = int.tryParse(
        RegExp(r'^\\d+').firstMatch(_texto(carta.dados, 'number'))?.group(0) ?? '',
      ) ?? 999999;
      if (i > 0 && i % 500 == 0) {
        await Future<void>.delayed(Duration.zero);
        if (!mounted) return;
      }
    }
    // A lista de coleções já segue a ordem oficial do catálogo: mais novas primeiro.
    // Usamos o ID da coleção, não o nome, pois nomes do índice podem variar.
    final ordemColecao = <String, int>{
      for (var i = 0; i < colecoes.length; i++)
        colecoes[i].nome.split('_').first: i,
    };

    List<Carta> buscar(String texto) {
      final termo = _normalizarChave(texto);
      if (termo.isEmpty) return <Carta>[];

      const tiposConhecidos = {
        'grass', 'grama', 'planta', 'fire', 'fogo', 'water', 'agua',
        'lightning', 'eletrico', 'electric', 'psychic', 'psiquico',
        'fighting', 'lutador', 'darkness', 'sombrio', 'noturno',
        'metal', 'metalico', 'fairy', 'fada', 'dragon', 'dragao',
        'colorless', 'incolor',
      };
      final ehBuscaTipo = tiposConhecidos.contains(termo);
      final ehBuscaNumero =
          RegExp(r'^\\d+(?:\\s*/\\s*\\d+)?$').hasMatch(texto.trim());

      final nomesEncontrados = <Carta>[];
      if (!ehBuscaTipo && !ehBuscaNumero) {
        for (final carta in todasCartas) {
          if ((nomesPesquisa[carta] ?? '').contains(termo)) {
            nomesEncontrados.add(carta);
          }
        }
      }

      final colecaoEncontrada = !ehBuscaTipo &&
          !ehBuscaNumero &&
          nomesEncontrados.isEmpty &&
          colecoes.any((colecao) =>
              _normalizarChave(colecao.nome).contains(termo));

      final resultados = <Carta>[];
      final candidatos = nomesEncontrados.isNotEmpty
          ? nomesEncontrados
          : (colecaoEncontrada ? todasCartas : todasCartas);

      for (final carta in candidatos) {
        final categoria = _categoriaDaCarta(carta);
        if (categoriaSelecionada != 'Todos' &&
            categoria != categoriaSelecionada) continue;

        if (ehBuscaTipo) {
          if (categoria != 'Pokémon' && categoria != 'Energia') continue;
          if (!_tiposDaCarta(carta).any(
            (tipo) => _tipoCanonico(tipo) == _tipoCanonico(termo),
          )) continue;
        } else if (ehBuscaNumero) {
          final numero = _texto(carta.dados, 'number').trim();
          final numeroDigitado = texto.trim();
          if (_normalizarChave(numero) != termo &&
              !RegExp('^' + RegExp.escape(numeroDigitado) + r'(?:\\s*/|\\s|$)')
                  .hasMatch(numero)) continue;
        } else if (nomesEncontrados.isNotEmpty) {
          // Correspondência exclusivamente com o nome canônico da carta.
          // Descrição, texto de efeito, slug e nome de arquivo não participam.
          if (!(nomesPesquisa[carta] ?? '').contains(termo)) continue;
        } else if (colecaoEncontrada) {
          if (!_normalizarChave(carta.collectionName).contains(termo)) continue;
        } else {
          continue;
        }
        resultados.add(carta);
      }

      resultados.sort((a, b) {
        final indiceA = ordemColecao[a.collectionId] ?? 999999;
        final indiceB = ordemColecao[b.collectionId] ?? 999999;
        final lancamento = ordemBusca == 'recentes'
            ? indiceA.compareTo(indiceB)
            : indiceB.compareTo(indiceA);
        if (lancamento != 0) return lancamento;
        final numero = (numerosPesquisa[a] ?? 999999)
            .compareTo(numerosPesquisa[b] ?? 999999);
        if (numero != 0) return numero;
        return a.nome.toLowerCase().compareTo(b.nome.toLowerCase());
      });
      return resultados;
    }

    Future<void> abrirResultados(
      BuildContext sheetContext,
      List<Carta> resultados,
    ) async {
      final termo = controller.text.trim();
      if (termo.isEmpty || resultados.isEmpty) return;
      // Mantém a pesquisa na pilha para que Voltar retorne ao campo de busca.
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => BuscaGlobalResultadosScreen(
            termo: termo,
            cartas: resultados,
            ordemColecao: ordemColecao,
            ordemInicial: ordemBusca,
          ),
        ),
      );
    }

    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop();
    await carregamento;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, atualizar) {
          final resultados = resultadosAtuais;
          final categorias = categoriasBusca;
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                16, 8, 16,
                MediaQuery.of(sheetContext).viewInsets.bottom + 16,
              ),
              child: SizedBox(
                height: MediaQuery.of(sheetContext).size.height * .82,
                child: Column(children: [
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Pesquisa global de cartas',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: controller,
                    autofocus: true,
                    textInputAction: TextInputAction.search,
                    onChanged: (_) {
                      debounceBusca?.cancel();
                      debounceBusca = Timer(const Duration(milliseconds: 450), () {
                        atualizar(() { resultadosAtuais = buscar(controller.text); });
                      });
                    },
                    onSubmitted: (_) {
                      resultadosAtuais = buscar(controller.text);
                      abrirResultados(sheetContext, resultadosAtuais);
                    },
                    decoration: InputDecoration(
                      hintText: 'Nome, número, Pokémon, tipo ou coleção',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: controller.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Mostrar resultados',
                              icon: const Icon(Icons.arrow_forward),
                              onPressed: () => abrirResultados(sheetContext, resultados),
                            ),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    value: categoriaSelecionada,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Categoria',
                      border: OutlineInputBorder(),
                    ),
                    items: ['Todos', ...categorias]
                        .map((v) => DropdownMenuItem(value: v, child: Text(v)))
                        .toList(),
                    onChanged: (v) => atualizar(() {
                      categoriaSelecionada = v ?? 'Todos';
                      resultadosAtuais = buscar(controller.text);
                    }),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      controller.text.trim().isEmpty
                          ? 'Digite para ver sugestões'
                          : '${resultados.length} cartas encontradas',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Expanded(
                    child: resultados.isEmpty
                        ? Center(
                            child: Text(
                              controller.text.trim().isEmpty
                                  ? 'As sugestões aparecerão aqui.'
                                  : 'Nenhuma carta encontrada.',
                            ),
                          )
                        : ListView.separated(
                            itemCount: resultados.length > 80 ? 80 : resultados.length,
                            separatorBuilder: (_, __) => const Divider(height: 1),
                            itemBuilder: (context, index) {
                              final carta = resultados[index];
                              final numero = _texto(carta.dados, 'number');
                              final tipos = _tiposDaCarta(carta).join(' • ');
                              return ListTile(
                                leading: SizedBox(
                                  width: 48,
                                  height: 64,
                                  child: Image.file(
                                    carta.arquivo,
                                    fit: BoxFit.contain,
                                    errorBuilder: (_, __, ___) =>
                                        const Icon(Icons.broken_image),
                                  ),
                                ),
                                title: Text(
                                  carta.nome,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  '${carta.collectionName}'
                                  '${numero.isEmpty ? '' : ' • $numero'}'
                                  '${tipos.isEmpty ? '' : ' • $tipos'}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onTap: () {
                                  Navigator.pop(sheetContext);
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => CartaDetalheScreen(carta: carta, cartas: resultados.take(80).toList(), initialIndex: index),
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                  ),
                  if (resultados.length > 80)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        'Mostrando 80 sugestões. Pressione Enter para abrir todos os resultados.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  const SizedBox(height: 4),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: resultados.isEmpty
                          ? null
                          : () => abrirResultados(sheetContext, resultados),
                      icon: const Icon(Icons.grid_view),
                      label: const Text('Abrir resultados'),
                    ),
                  ),
                ]),
              ),
            ),
          );
        },
      ),
    );
    debounceBusca?.cancel();
    controller.dispose();
  }

  String _nomePasta(Directory pasta) {
    final caminho = pasta.path.endsWith(Platform.pathSeparator)
        ? pasta.path.substring(0, pasta.path.length - 1)
        : pasta.path;
    return caminho.split(Platform.pathSeparator).last;
  }

  @override
  Widget build(BuildContext context) {
    final selecionada = colecaoSelecionada;
    final cartasExibidas = selecionada?.cartas.where(_cartaPassaFiltros).toList() ?? <Carta>[];
    // Garante a ordem numérica também na lista efetivamente entregue à grade,
    // independentemente da origem/cache usado para carregar a coleção.
    if (selecionada != null) {
      _ordenarCartas(cartasExibidas, porNumeroAbsoluto: true);
    }

    return WillPopScope(
      onWillPop: () async {
        if (colecaoSelecionada != null) {
          setState(() {
            colecaoSelecionada = null;
            filtroTipo = 'Todos';
            filtroRaridade = 'Todas';
            filtroCategoria = 'Todas';
          });
          _restaurarPosicaoCatalogo();
          return false;
        }
        return true;
      },
      child: Scaffold(
      drawer: Drawer(
        child: SafeArea(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              const DrawerHeader(
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: Text('Pokemon TCG Manager',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.collections_bookmark_outlined),
                title: const Text('Coleções'),
                onTap: () => Navigator.pop(context),
              ),
              ListTile(
                leading: const Icon(Icons.emoji_events_outlined),
                title: const Text('Torneios presenciais'),
                subtitle: const Text('Resultados e classificações'),
                onTap: () {
                  Navigator.pop(context);
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const LimitlessTournamentsScreen(),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
      appBar: AppBar(
        title: Text(selecionada == null ? (_bibliotecaJapan ? 'Japan' : 'Internacional') : selecionada.nome),
        bottom: selecionada == null
            ? PreferredSize(
                preferredSize: const Size.fromHeight(48),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment<String>(value: 'Internacional', label: Text('Internacional')),
                      ButtonSegment<String>(value: 'Japan', label: Text('Japan')),
                    ],
                    selected: {_bibliotecaJapan ? 'Japan' : 'Internacional'},
                    onSelectionChanged: (values) {
                      if (values.isNotEmpty) _trocarBiblioteca(values.first);
                    },
                  ),
                ),
              )
            : null,
        actions: [
          IconButton(tooltip: 'Pesquisa global', onPressed: _abrirBuscaGlobal, icon: const Icon(Icons.manage_search)),
          if (selecionada != null)
            PopupMenuButton<String>(
              tooltip: 'Opções da coleção',
              onSelected: (value) {
                if (value == 'logo') _selecionarLogoColecao(selecionada!);
                if (value == 'date') _definirDataLancamento(selecionada!);
              },
              itemBuilder: (context) => [
                PopupMenuItem(value: 'logo', child: Text(selecionada!.logo == null ? 'Adicionar logo' : 'Alterar logo')),
                const PopupMenuItem(value: 'date', child: Text('Definir data de lançamento')),
              ],
            ),
          if (selecionada != null)
            IconButton(tooltip: 'Filtrar cartas', onPressed: _abrirFiltrosColecao, icon: const Icon(Icons.filter_list)),
          ValueListenableBuilder<bool>(
            valueListenable: modoEscuroGlobal,
            builder: (context, escuro, _) => IconButton(
              tooltip: escuro ? 'Ativar modo claro' : 'Ativar modo escuro',
              onPressed: () async {
                final novoTema = !escuro;
                modoEscuroGlobal.value = novoTema;
                final preferencias = await SharedPreferences.getInstance();
                await preferencias.setBool('modo_escuro', novoTema);
              },
              icon: Icon(escuro ? Icons.light_mode : Icons.dark_mode)),
          ),
          IconButton(tooltip: 'Importar coleção', onPressed: importarColecaoManual, icon: const Icon(Icons.create_new_folder_outlined)),
          IconButton(tooltip: 'Atualizar', onPressed: carregarColecoes, icon: const Icon(Icons.refresh)),
        ],
      ),
      floatingActionButton: carregando || erroMsg.isNotEmpty || colecoes.isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: _abrirBuscaColecao,
              icon: const Icon(Icons.search),
              label: const Text('Buscar coleção'),
            ),
      body: carregando || carregandoColecao
          ? const Center(child: CircularProgressIndicator())
          : erroMsg.isNotEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.error_outline, size: 42),
                        const SizedBox(height: 12),
                        Text(erroMsg, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        ElevatedButton(
                          onPressed: carregarColecoes,
                          child: const Text('Tentar novamente'),
                        ),
                      ],
                    ),
                  ),
                )
              : selecionada == null
                  ? GridView.builder(
                      key: const PageStorageKey<String>('catalogo-colecoes'),
                      controller: _catalogoScrollController,
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 2,
                        childAspectRatio: 1.18,
                        crossAxisSpacing: 12,
                        mainAxisSpacing: 12,
                      ),
                      itemCount: colecoes.length,
                      itemBuilder: (context, index) {
                        final item = colecoes[index];
                        return InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () {
                            _catalogoScrollOffset = _catalogoScrollController.hasClients
                                ? _catalogoScrollController.offset
                                : _catalogoScrollOffset;
                            _abrirColecao(item);
                          },
                          child: Card(
                            margin: EdgeInsets.zero,
                            clipBehavior: Clip.antiAlias,
                            child: Stack(
                              children: [
                                Padding(
                                  padding: const EdgeInsets.all(10),
                                  child: Column(
                                    children: [
                                      Expanded(
                                        child: _imagemLogo(item),
                                      ),
                                  const SizedBox(height: 6),
                                  Text(
                                    item.nome.replaceFirst(RegExp(r'^\d+_'), '').replaceAll('_', ' '),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(fontWeight: FontWeight.w600),
                                  ),
                                      Text('${item.totalCartas} cartas',
                                          style: Theme.of(context).textTheme.bodySmall),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    )
                  : selecionada.cartas.isEmpty
                      ? const Center(child: Text('Nenhuma imagem encontrada nesta coleção.'))
                      : cartasExibidas.isEmpty
                          ? const Center(child: Text('Nenhuma carta corresponde aos filtros.'))
                          : Column(children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                                child: Row(children: [
                                  Expanded(child: Text('${cartasExibidas.length} de ${selecionada.cartas.length} cartas')),
                                  TextButton.icon(onPressed: _abrirFiltrosColecao, icon: const Icon(Icons.filter_list), label: const Text('Filtros')),
                                ]),
                              ),
                              Expanded(child: GridView.builder(
                          padding: const EdgeInsets.fromLTRB(1, 1, 1, 96),
                          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            childAspectRatio: 0.70,
                            crossAxisSpacing: 1,
                            mainAxisSpacing: 1,
                          ),
                          itemCount: cartasExibidas.length,
                          itemBuilder: (context, index) {
                            final carta = cartasExibidas[index];
                            return InkWell(
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => CartaDetalheScreen(carta: carta, cartas: cartasExibidas, initialIndex: index),
                                ),
                              ),
                              child: Card(
                                margin: EdgeInsets.zero,
                                clipBehavior: Clip.antiAlias,
                                child: Image.file(
                                  carta.arquivo,
                                  fit: BoxFit.contain,
                                  errorBuilder: (_, __, ___) =>
                                      const Icon(Icons.broken_image, size: 42),
                                ),
                              ),
                            );
                          },
                        )),
                              ]),
    ),
    );
  }
}

class CartasScreen extends StatelessWidget {
  final Colecao colecao;

  const CartasScreen({super.key, required this.colecao});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(colecao.nome)),
      body: colecao.cartas.isEmpty
          ? const Center(child: Text('Nenhuma imagem encontrada nesta coleção.'))
          : GridView.builder(
              padding: const EdgeInsets.all(1),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                childAspectRatio: 0.70,
                crossAxisSpacing: 1,
                mainAxisSpacing: 1,
              ),
              itemCount: colecao.cartas.length,
              itemBuilder: (context, index) {
                final carta = colecao.cartas[index];
                return InkWell(
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => CartaDetalheScreen(carta: carta, cartas: colecao.cartas, initialIndex: index),
                    ),
                  ),
                  child: Card(
                    margin: EdgeInsets.zero,
                    clipBehavior: Clip.antiAlias,
                    child: Image.file(
                      carta.arquivo,
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => Container(
                        width: double.infinity,
                        color: Theme.of(context).colorScheme.surfaceVariant,
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(Icons.image_not_supported_outlined, size: 34),
                            const SizedBox(height: 10),
                            Text(carta.nome, textAlign: TextAlign.center,
                              maxLines: 3, overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleSmall),
                            const SizedBox(height: 6),
                            Text((carta.dados?['number'] ?? '').toString(),
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodySmall),
                            Text(carta.collectionName, textAlign: TextAlign.center,
                              maxLines: 2, overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }
}

class BuscaGlobalResultadosScreen extends StatefulWidget {
  final String termo;
  final List<Carta> cartas;
  final Map<String, int> ordemColecao;
  final String ordemInicial;

  const BuscaGlobalResultadosScreen({
    super.key,
    required this.termo,
    required this.cartas,
    required this.ordemColecao,
    required this.ordemInicial,
  });

  @override
  State<BuscaGlobalResultadosScreen> createState() =>
      _BuscaGlobalResultadosScreenState();
}

class _BuscaGlobalResultadosScreenState
    extends State<BuscaGlobalResultadosScreen> {
  late String ordem;
  late List<Carta> cartasOrdenadas;

  @override
  void initState() {
    super.initState();
    ordem = widget.ordemInicial;
    cartasOrdenadas = List<Carta>.of(widget.cartas);
    _ordenarCartas();
  }

  void _ordenarCartas() {
    cartasOrdenadas.sort((a, b) {
      final indiceA = widget.ordemColecao[a.collectionId] ?? 999999;
      final indiceB = widget.ordemColecao[b.collectionId] ?? 999999;
      final lancamento = ordem == 'recentes'
          ? indiceA.compareTo(indiceB)
          : indiceB.compareTo(indiceA);
      if (lancamento != 0) return lancamento;
      final numeroA = int.tryParse(
        RegExp(r'^\\d+').firstMatch((a.dados?['number']?.toString() ?? ''))?.group(0) ?? '',
      ) ?? 999999;
      final numeroB = int.tryParse(
        RegExp(r'^\\d+').firstMatch((b.dados?['number']?.toString() ?? ''))?.group(0) ?? '',
      ) ?? 999999;
      if (numeroA != numeroB) return numeroA.compareTo(numeroB);
      return a.nome.toLowerCase().compareTo(b.nome.toLowerCase());
    });
  }

  Future<void> _alterarOrdem(String? novaOrdem) async {
    if (novaOrdem == null) return;
    setState(() {
      ordem = novaOrdem;
      _ordenarCartas();
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('ordem_busca_global', novaOrdem);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Resultados da busca'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '"${widget.termo}"',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                Text('${cartasOrdenadas.length} cartas'),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: DropdownButtonFormField<String>(
              value: ordem,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Ordem de exibição',
                border: OutlineInputBorder(),
                contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
              items: const [
                DropdownMenuItem(
                  value: 'recentes',
                  child: Text('Mais recentes primeiro'),
                ),
                DropdownMenuItem(
                  value: 'antigos',
                  child: Text('Mais antigos primeiro'),
                ),
              ],
              onChanged: _alterarOrdem,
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
              itemCount: cartasOrdenadas.length,
              itemBuilder: (context, index) {
                final carta = cartasOrdenadas[index];
                return InkWell(
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => CartaDetalheScreen(carta: carta, cartas: cartasOrdenadas, initialIndex: index),
                    ),
                  ),
                  child: Card(
                    margin: EdgeInsets.zero,
                    clipBehavior: Clip.antiAlias,
                    child: Image.file(
                      carta.arquivo,
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) =>
                          const Icon(Icons.broken_image, size: 42),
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

class CartaDetalheScreen extends StatefulWidget {
  final Carta carta;
  final List<Carta> cartas;
  final int initialIndex;

  const CartaDetalheScreen({
    super.key,
    required this.carta,
    this.cartas = const <Carta>[],
    this.initialIndex = 0,
  });

  @override
  State<CartaDetalheScreen> createState() => _CartaDetalheScreenState();
}

class _CartaDetalheScreenState extends State<CartaDetalheScreen> {
  late final PageController _pageController;
  late final List<Carta> _cartas;
  late int _indiceAtual;

  Carta get carta => _cartas[_indiceAtual];

  @override
  void initState() {
    super.initState();
    _cartas = widget.cartas.isEmpty ? <Carta>[widget.carta] : widget.cartas;
    _indiceAtual = widget.initialIndex.clamp(0, _cartas.length - 1).toInt();
    _pageController = PageController(initialPage: _indiceAtual);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> copiarParaDownload(BuildContext context) async {
    try {
      final pastaDownload = Directory('/sdcard/Download');
      if (!await pastaDownload.exists()) {
        await pastaDownload.create(recursive: true);
      }
      final nomeArquivo = carta.arquivo.uri.pathSegments.last;
      final destino = File('${pastaDownload.path}/$nomeArquivo');
      await carta.arquivo.copy(destino.path);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Carta copiada para Downloads!')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro ao copiar: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(carta.nome, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (_cartas.length > 1)
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text('${_indiceAtual + 1}/${_cartas.length}'),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: PageView.builder(
              controller: _pageController,
              itemCount: _cartas.length,
              onPageChanged: (index) => setState(() => _indiceAtual = index),
              itemBuilder: (context, index) => InteractiveViewer(
                minScale: 0.8,
                maxScale: 5,
                child: Center(
                  child: Image.file(
                    _cartas[index].arquivo,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) =>
                        const Icon(Icons.broken_image, size: 64),
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: ElevatedButton.icon(
              onPressed: () => copiarParaDownload(context),
              icon: const Icon(Icons.download),
              label: const Text('Copiar para Downloads'),
              style: ElevatedButton.styleFrom(
                minimumSize: const Size(double.infinity, 50),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
