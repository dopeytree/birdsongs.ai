import 'dart:convert';

/// One class a model can output.
class SpeciesLabel {
  const SpeciesLabel(this.sci, this.common, {this.animal = true, this.taxonClass = ''});

  final String sci;
  final String common;

  /// False for sound classes such as "Engine" or "Human vocal".
  final bool animal;

  /// Normalized taxonomic class (`'aves'`, `'mammalia'`, `'amphibia'`, `'insecta'`, or `''`).
  final String taxonClass;

  SpeciesLabel withCommon(String name) =>
      SpeciesLabel(sci, name, animal: animal, taxonClass: taxonClass);
}

final Map<String, String> _knownTaxonClasses = {};

/// Normalizes a raw class / taxon_group cell to `'mammalia'`, `'amphibia'`,
/// `'insecta'`, `'aves'`, or `''`.
String normalizeTaxonClass(String raw) {
  final c = raw.trim().toLowerCase();
  if (c.isEmpty) return '';
  if (c.contains('mammal')) return 'mammalia';
  if (c.contains('amphib')) return 'amphibia';
  if (c.contains('insect')) return 'insecta';
  if (c.contains('aves') || c.contains('bird')) return 'aves';
  return '';
}

const _mammalGenera = <String>{
  'Felis', 'Canis', 'Vulpes', 'Cervus', 'Capreolus', 'Dama', 'Muntiacus',
  'Sciurus', 'Meles', 'Lutra', 'Mustela', 'Martes', 'Erinaceus', 'Lepus',
  'Oryctolagus', 'Ovis', 'Bos', 'Equus', 'Sus', 'Rattus', 'Mus',
  'Pipistrellus', 'Nyctalus', 'Myotis', 'Plecotus', 'Eptesicus', 'Rhinolophus',
  'Barbastella', 'Vespertilio', 'Hypsugo', 'Miniopterus', 'Tadarida', 'Lasiurus',
  'Lasionycteris', 'Perimyotis', 'Corynorhinus',
  'Phoca', 'Halichoerus', 'Tursiops', 'Delphinus',
};

const _amphibianGenera = <String>{
  'Rana', 'Pelophylax', 'Bufo', 'Epidalea', 'Hyla', 'Lissotriton', 'Triturus',
  'Salamandra', 'Alytes', 'Bombina', 'Xenopus', 'Lithobates', 'Pseudacris',
  'Anaxyrus',
};

const _insectGenera = <String>{
  'Gryllus', 'Acheta', 'Tettigonia', 'Chorthippus', 'Omocestus', 'Pholidoptera',
  'Metrioptera', 'Cicada', 'Magicicada', 'Neotibicen', 'Oecanthus', 'Nemobius',
  'Conocephalus', 'Bombus', 'Apis', 'Vespa',
};

final _mammalWords = RegExp(
  r'\b(bat|bats|deer|fox|foxes|squirrel|badger|otter|cat|dog|sheep|cow|horse|seal|whale|dolphin|mouse|rat|hedgehog|rabbit|hare)(?:\s*\([^)]*\))?$',
  caseSensitive: false,
);
final _amphibianWords = RegExp(
  r'\b(frog|frogs|toad|toads|newt|newts|salamander|peeper|bullfrog|treefrog)(?:\s*\([^)]*\))?$',
  caseSensitive: false,
);
final _insectWords = RegExp(
  r'\b(cricket|crickets|grasshopper|katydid|cicada|bush-cricket|locust|bee|bees|wasp|hornet|mosquito)(?:\s*\([^)]*\))?$',
  caseSensitive: false,
);

/// Resolves the normalized taxonomic class (`'mammalia'`, `'amphibia'`,
/// `'insecta'`, `'aves'`, or `''`) for [sci] and optional [common] name.
String taxonClassOf(String sci, [String common = '']) {
  final trimmedSci = sci.trim();
  if (trimmedSci.isNotEmpty) {
    final cached = _knownTaxonClasses[trimmedSci];
    if (cached != null && cached.isNotEmpty) return cached;
    final genus = trimmedSci.split(' ').first;
    if (_mammalGenera.contains(genus)) return 'mammalia';
    if (_amphibianGenera.contains(genus)) return 'amphibia';
    if (_insectGenera.contains(genus)) return 'insecta';
  }
  final trimmedCommon = common.trim();
  if (trimmedCommon.isNotEmpty) {
    if (_mammalWords.hasMatch(trimmedCommon)) return 'mammalia';
    if (_amphibianWords.hasMatch(trimmedCommon)) return 'amphibia';
    if (_insectWords.hasMatch(trimmedCommon)) return 'insecta';
  }
  return '';
}

final _binomial = RegExp(r"^[A-Z][a-z\-]+ [a-z\-]+( [a-z\-]+)?$");

bool looksLikeSpecies(String sci) => _binomial.hasMatch(sci);

const _soundClassWords = {'Human', 'Power', 'Motor', 'Domestic', 'Home', 'Background'};
const _nonAnimalClasses = [
  'sound',
  'noise',
  'human',
  'environmental',
  'mechanical',
  'anthropogenic',
  'music',
  'vehicle',
  'weather',
  'abiotic',
  'non-animal',
  'background',
  'other',
  'unknown',
];

bool isAnimalLabel(String sci, [String common = '', String cls = '']) {
  if (!looksLikeSpecies(sci)) return false;
  if (sci == common) return false; // BirdNET v2.4/v3 write sound classes twice
  if (sci == 'Homo sapiens') return false;
  if (_soundClassWords.contains(sci.split(' ').first)) return false;
  final c = cls.toLowerCase();
  if (c.isNotEmpty && _nonAnimalClasses.any(c.contains)) {
    return false;
  }
  return true;
}

/// Reads any of the label formats in use:
///
/// * BirdNET: `Scientific name_Common name[_code]`, one per line
/// * Perch: `Scientific name`, one per line
/// * CSV with a header naming `sci_name`/`scientific_name` and
///   `com_name`/`common_name`, separated by `;`, `,` or tabs
/// * headerless tab- or `;`-separated rows such as `BN00001<TAB>Sci<TAB>Common`
List<SpeciesLabel> parseLabels(String text) {
  final lines = const LineSplitter()
      .convert(text)
      .map((l) => l.replaceAll('\r', '').trim())
      .where((l) => l.isNotEmpty)
      .toList();
  if (lines.isEmpty) return const [];

  final head = lines.first.toLowerCase();
  if (head.contains('sci_name') || head.contains('scientific_name')) {
    return _parseWithHeader(lines);
  }
  return lines.map(_parseLine).toList(growable: false);
}

String _delimiterOf(String line) {
  if (line.contains('\t')) return '\t';
  if (line.contains(';')) return ';';
  return ',';
}

List<SpeciesLabel> _parseWithHeader(List<String> lines) {
  final d = _delimiterOf(lines.first);
  final header = lines.first.split(d).map((h) => h.trim().toLowerCase()).toList();
  int col(List<String> names) {
    for (final n in names) {
      final i = header.indexOf(n);
      if (i >= 0) return i;
    }
    return -1;
  }

  final iSci = col(['sci_name', 'scientific_name']);
  final iCom = col(['com_name', 'common_name']);
  final iCls = col(['class', 'taxon_group']);
  final out = <SpeciesLabel>[];
  for (final line in lines.skip(1)) {
    final cells = line.split(d);
    String at(int i) => i >= 0 && i < cells.length ? cells[i].trim() : '';
    final sci = at(iSci);
    final common = at(iCom);
    final rawCls = at(iCls);
    final normCls = normalizeTaxonClass(rawCls);
    if (sci.isNotEmpty && normCls.isNotEmpty) {
      _knownTaxonClasses[sci] = normCls;
    }
    out.add(SpeciesLabel(sci, common.isEmpty ? sci : common,
        animal: isAnimalLabel(sci, common, rawCls), taxonClass: normCls));
  }
  return out;
}

SpeciesLabel _parseLine(String line) {
  if (line.contains('\t') || line.contains(';')) {
    final cells = line.split(_delimiterOf(line)).map((c) => c.trim()).toList();
    final iSci = cells.indexWhere(looksLikeSpecies);
    if (iSci >= 0) {
      final sci = cells[iSci];
      final common = iSci + 1 < cells.length ? cells[iSci + 1] : '';
      return SpeciesLabel(sci, common.isEmpty ? sci : common,
          animal: isAnimalLabel(sci, common, ''));
    }
    final name = cells.firstWhere((c) => c.isNotEmpty, orElse: () => line);
    return SpeciesLabel(name, name, animal: false);
  }
  if (line.contains('_')) {
    final parts = line.split('_');
    final sci = parts[0].trim();
    final common = parts.length > 1 ? parts[1].trim() : '';
    return SpeciesLabel(sci, common.isEmpty ? sci : common,
        animal: isAnimalLabel(sci, common, ''));
  }
  // Perch writes scientific names alone; sound classes are single words.
  return SpeciesLabel(line, line, animal: looksLikeSpecies(line));
}

/// Scientific name to common name, from any parsed label list.
Map<String, String> namesOf(List<SpeciesLabel> labels) => {
      for (final l in labels)
        if (l.common.isNotEmpty && l.common != l.sci) l.sci: l.common,
    };
