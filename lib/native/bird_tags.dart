import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import 'species_traits.dart';

/// A natural-history bird group or contextual tag for quick navigation across
/// BirdCard, Filters, No pecking order, and the Codex.
class BirdTag {
  const BirdTag(this.id, this.label, this.icon, {this.isContext = false});

  final String id;
  final String label;
  final IconData icon;

  /// True for dynamic contextual tags (`likely`, `heard`, `nocturnal`) rather
  /// than taxonomic bird groups.
  final bool isContext;

  @override
  bool operator ==(Object other) => other is BirdTag && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// Curated natural-history bird tags, ordered naturally for field guides.
const allBirdTags = <BirdTag>[
  // Contextual tags
  BirdTag('likely', 'Likely today', Symbols.my_location, isContext: true),
  BirdTag('heard', 'Heard by me', Symbols.favorite, isContext: true),
  BirdTag('nocturnal', 'Nocturnal', Symbols.nights_stay, isContext: true),
  // Taxonomic groups
  BirdTag('raptors', 'Raptors', Symbols.air),
  BirdTag('owls', 'Owls', Symbols.visibility),
  BirdTag('waterfowl', 'Waterfowl', Symbols.water),
  BirdTag('waders', 'Waders', Symbols.waves),
  BirdTag('gulls', 'Gulls & Terns', Symbols.sailing),
  BirdTag('herons', 'Herons & Storks', Symbols.water_drop),
  BirdTag('corvids', 'Corvids', Symbols.raven),
  BirdTag('tits', 'Tits', Symbols.eco),
  BirdTag('finches', 'Finches', Symbols.grain),
  BirdTag('thrushes', 'Thrushes', Symbols.music_note),
  BirdTag('warblers', 'Warblers', Symbols.park),
  BirdTag('woodpeckers', 'Woodpeckers', Symbols.forest),
  BirdTag('swallows', 'Swallows & Swifts', Symbols.flight),
  BirdTag('pigeons', 'Pigeons & Doves', Symbols.flutter_dash),
  BirdTag('songbirds', 'Songbirds', Symbols.graphic_eq),
];

final Map<String, BirdTag> _tagById = {for (final t in allBirdTags) t.id: t};

BirdTag? birdTagById(String? id) => id == null ? null : _tagById[id];

/// Maps exact GBIF order/family names (lowercased) to tag IDs.
const _orderToTag = <String, String>{
  'accipitriformes': 'raptors',
  'falconiformes': 'raptors',
  'cathartiformes': 'raptors',
  'strigiformes': 'owls',
  'anseriformes': 'waterfowl',
  'pelecaniformes': 'herons',
  'ciconiiformes': 'herons',
  'piciformes': 'woodpeckers',
  'columbiformes': 'pigeons',
  'apodiformes': 'swallows',
};

const _familyToTag = <String, String>{
  'accipitridae': 'raptors',
  'falconidae': 'raptors',
  'pandionidae': 'raptors',
  'cathartidae': 'raptors',
  'strigidae': 'owls',
  'tytonidae': 'owls',
  'anatidae': 'waterfowl',
  'charadriidae': 'waders',
  'scolopacidae': 'waders',
  'haematopodidae': 'waders',
  'recurvirostridae': 'waders',
  'burhinidae': 'waders',
  'laridae': 'gulls',
  'stercorariidae': 'gulls',
  'ardeidae': 'herons',
  'ciconiidae': 'herons',
  'threskiornithidae': 'herons',
  'corvidae': 'corvids',
  'paridae': 'tits',
  'aegithalidae': 'tits',
  'remizidae': 'tits',
  'fringillidae': 'finches',
  'turdidae': 'thrushes',
  'muscicapidae': 'thrushes',
  'sylviidae': 'warblers',
  'phylloscopidae': 'warblers',
  'acrocephalidae': 'warblers',
  'locustellidae': 'warblers',
  'cettiidae': 'warblers',
  'parulidae': 'warblers',
  'picidae': 'woodpeckers',
  'hirundinidae': 'swallows',
  'apodidae': 'swallows',
  'columbidae': 'pigeons',
  'troglodytidae': 'songbirds',
  'sittidae': 'songbirds',
  'certhiidae': 'songbirds',
  'regulidae': 'songbirds',
  'sturnidae': 'songbirds',
  'passeridae': 'songbirds',
  'emberizidae': 'songbirds',
  'motacillidae': 'songbirds',
  'alaudidae': 'songbirds',
  'prunellidae': 'songbirds',
  'cardinalidae': 'songbirds',
  'icteridae': 'songbirds',
};

/// Instant offline genus fallback so all 10,000+ Codex species receive accurate
/// group tags immediately without waiting on network GBIF lookups.
const _genusToTag = <String, String>{
  // Raptors
  'accipiter': 'raptors', 'buteo': 'raptors', 'falco': 'raptors', 'aquila': 'raptors',
  'haliaeetus': 'raptors', 'circus': 'raptors', 'milvus': 'raptors', 'pandion': 'raptors',
  'pernis': 'raptors', 'gyps': 'raptors', 'elanoides': 'raptors', 'elanus': 'raptors',
  'cathartes': 'raptors', 'coragyps': 'raptors', 'caracara': 'raptors',
  // Owls
  'strix': 'owls', 'tyto': 'owls', 'asio': 'owls', 'bubo': 'owls', 'athene': 'owls',
  'otus': 'owls', 'megascops': 'owls', 'glaucidium': 'owls', 'aegolius': 'owls', 'surnia': 'owls',
  // Waterfowl
  'anas': 'waterfowl', 'anser': 'waterfowl', 'branta': 'waterfowl', 'cygnus': 'waterfowl',
  'aythya': 'waterfowl', 'mareca': 'waterfowl', 'spatula': 'waterfowl', 'tadorna': 'waterfowl',
  'mergus': 'waterfowl', 'bucephala': 'waterfowl', 'melanitta': 'waterfowl', 'somateria': 'waterfowl',
  'aix': 'waterfowl', 'clangula': 'waterfowl', 'oxyura': 'waterfowl',
  // Waders
  'charadrius': 'waders', 'pluvialis': 'waders', 'vanellus': 'waders', 'calidris': 'waders',
  'tringa': 'waders', 'numenius': 'waders', 'limosa': 'waders', 'gallinago': 'waders',
  'scolopax': 'waders', 'haematopus': 'waders', 'recurvirostra': 'waders', 'himantopus': 'waders',
  'actitis': 'waders', 'arenaria': 'waders', 'burhinus': 'waders', 'phalaropus': 'waders',
  // Gulls & Terns
  'larus': 'gulls', 'chroicocephalus': 'gulls', 'ichthyaetus': 'gulls', 'rissa': 'gulls',
  'sterna': 'gulls', 'sternula': 'gulls', 'thalasseus': 'gulls', 'chlidonias': 'gulls',
  'hydroprogne': 'gulls', 'stercorarius': 'gulls',
  // Herons & Storks
  'ardea': 'herons', 'egretta': 'herons', 'bubulcus': 'herons', 'botaurus': 'herons',
  'ixobrychus': 'herons', 'nycticorax': 'herons', 'ciconia': 'herons', 'platalea': 'herons',
  'plegadis': 'herons', 'butorides': 'herons',
  // Corvids
  'corvus': 'corvids', 'coloeus': 'corvids', 'pica': 'corvids', 'garrulus': 'corvids',
  'cyanocitta': 'corvids', 'aphelocoma': 'corvids', 'pyrrhocorax': 'corvids', 'nucifraga': 'corvids',
  // Tits
  'parus': 'tits', 'cyanistes': 'tits', 'periparus': 'tits', 'lophophanes': 'tits',
  'poecile': 'tits', 'baeolophus': 'tits', 'aegithalos': 'tits', 'psaltriparus': 'tits',
  // Finches
  'fringilla': 'finches', 'carduelis': 'finches', 'chloris': 'finches', 'spinus': 'finches',
  'linaria': 'finches', 'acanthis': 'finches', 'pyrrhula': 'finches', 'loxia': 'finches',
  'coccothraustes': 'finches', 'haemorhous': 'finches', 'carpodacus': 'finches', 'serinus': 'finches',
  // Thrushes & Robins
  'turdus': 'thrushes', 'erithacus': 'thrushes', 'luscinia': 'thrushes', 'phoenicurus': 'thrushes',
  'saxicola': 'thrushes', 'oenanthe': 'thrushes', 'sialia': 'thrushes', 'catharus': 'thrushes',
  'hylocichla': 'thrushes', 'muscicapa': 'thrushes', 'ficedula': 'thrushes',
  // Warblers
  'sylvia': 'warblers', 'curruca': 'warblers', 'phylloscopus': 'warblers', 'acrocephalus': 'warblers',
  'locustella': 'warblers', 'cettia': 'warblers', 'hippolais': 'warblers', 'setophaga': 'warblers',
  'geothlypis': 'warblers', 'leiothlypis': 'warblers', 'mniotilta': 'warblers', 'seiurus': 'warblers',
  // Woodpeckers
  'dendrocopos': 'woodpeckers', 'dryobates': 'woodpeckers', 'dryocopus': 'woodpeckers',
  'picus': 'woodpeckers', 'picoides': 'woodpeckers', 'melanerpes': 'woodpeckers',
  'colaptes': 'woodpeckers', 'sphyrapicus': 'woodpeckers', 'jynx': 'woodpeckers',
  // Swallows & Swifts
  'hirundo': 'swallows', 'delichon': 'swallows', 'riparia': 'swallows', 'tachycineta': 'swallows',
  'progne': 'swallows', 'petrochelidon': 'swallows', 'apus': 'swallows', 'chaetura': 'swallows',
  // Pigeons & Doves
  'columba': 'pigeons', 'streptopelia': 'pigeons', 'zenaida': 'pigeons', 'columbina': 'pigeons',
  // Songbirds
  'troglodytes': 'songbirds', 'sitta': 'songbirds', 'certhia': 'songbirds', 'regulus': 'songbirds',
  'sturnus': 'songbirds', 'passer': 'songbirds', 'emberiza': 'songbirds', 'motacilla': 'songbirds',
  'anthus': 'songbirds', 'alauda': 'songbirds', 'lullula': 'songbirds', 'prunella': 'songbirds',
  'cardinalis': 'songbirds', 'zonotrichia': 'songbirds', 'melospiza': 'songbirds', 'junco': 'songbirds',
};

final _commonPatterns = <(RegExp, String)>[
  (RegExp(r'\b(owl|owlet|boobook)\b', caseSensitive: false), 'owls'),
  (RegExp(r'\b(hawk|eagle|falcon|buzzard|kite|harrier|kestrel|osprey|vulture|merlin|hobby|goshawk|sparrowhawk|caracara|condor)\b', caseSensitive: false), 'raptors'),
  (RegExp(r'\b(duck|goose|swan|teal|wigeon|mallard|pintail|shoveler|gadwall|pochard|scaup|eider|scoter|merganser|goldeneye|shelduck|bufflehead|canvasback)\b', caseSensitive: false), 'waterfowl'),
  (RegExp(r'\b(plover|sandpiper|curlew|snipe|woodcock|lapwing|oystercatcher|avocet|stilt|godwit|whimbrel|redshank|greenshank|dunlin|knot|turnstone|sanderling|phalarope|dotterel|killdeer|yellowlegs)\b', caseSensitive: false), 'waders'),
  (RegExp(r'\b(gull|tern|kittiwake|skua|jaeger|noddy|skimmer)\b', caseSensitive: false), 'gulls'),
  (RegExp(r'\b(heron|egret|bittern|stork|ibis|spoonbill)\b', caseSensitive: false), 'herons'),
  (RegExp(r'\b(crow|raven|rook|jackdaw|magpie|jay|chough|nutcracker|treepie)\b', caseSensitive: false), 'corvids'),
  (RegExp(r'\b(tit|titmouse|chickadee|bushtit)\b', caseSensitive: false), 'tits'),
  (RegExp(r'\b(finch|linnet|siskin|crossbill|redpoll|brambling|serin|canary|twite|grosbeak|hawfinch|bullfinch|greenfinch|goldfinch|chaffinch)\b', caseSensitive: false), 'finches'),
  (RegExp(r'\b(thrush|blackbird|robin|redwing|fieldfare|ring ouzel|nightingale|redstart|wheatear|stonechat|whinchat|bluebird|flycatcher|chat)\b', caseSensitive: false), 'thrushes'),
  (RegExp(r'\b(warbler|chiffchaff|blackcap|whitethroat|yellowthroat|ovenbird|waterthrush|parula|goldcrest|firecrest)\b', caseSensitive: false), 'warblers'),
  (RegExp(r'\b(woodpecker|sapsucker|flicker|wryneck|piculet)\b', caseSensitive: false), 'woodpeckers'),
  (RegExp(r'\b(swallow|martin|swift|swiftlet)\b', caseSensitive: false), 'swallows'),
  (RegExp(r'\b(pigeon|dove)\b', caseSensitive: false), 'pigeons'),
  (RegExp(r'\b(wren|nuthatch|treecreeper|starling|sparrow|bunting|lark|wagtail|pipit|dunnock|cardinal|junco|towhee|oriole|tanager|vireo|kinglet|creeper|shrike|waxwing|dipper)\b', caseSensitive: false), 'songbirds'),
];

final _nocturnalPattern = RegExp(
  r'\b(owl|owlet|boobook|nightjar|nighthawk|poorwill|whip-poor-will|potoo|frogmouth|oilbird|night heron|bittern|stone-curlew|thick-knee|corncrake)\b',
  caseSensitive: false,
);

/// Computes the matching [BirdTag]s for a species, combining cached GBIF
/// taxonomy, instant offline genus/name classification, and live context
/// (geomodel likelihood today, heard life list, nocturnal activity).
List<BirdTag> tagsForSpecies({
  required String sci,
  required String common,
  SpeciesTrait? trait,
  double? likelihoodToday,
  bool heardByMe = false,
  double? meanActiveHour,
}) {
  final ids = <String>{};

  // 1. Taxonomic group (prefer GBIF family/order, fall back to instant genus/common name).
  String? group;
  final fam = trait?.family?.trim().toLowerCase();
  final ord = trait?.order?.trim().toLowerCase();
  if (fam != null && _familyToTag.containsKey(fam)) {
    group = _familyToTag[fam];
  } else if (ord != null && _orderToTag.containsKey(ord)) {
    group = _orderToTag[ord];
  }
  if (group == null) {
    final genus = sci.trim().split(' ').first.toLowerCase();
    group = _genusToTag[genus];
  }
  if (group == null) {
    for (final (re, id) in _commonPatterns) {
      if (re.hasMatch(common)) {
        group = id;
        break;
      }
    }
  }
  if (group != null) ids.add(group);

  // 2. Dynamic contextual tags.
  if (likelihoodToday != null && likelihoodToday >= 0.05) {
    ids.add('likely');
  }
  if (heardByMe) {
    ids.add('heard');
  }
  final isNightHour = meanActiveHour != null && (meanActiveHour >= 21.0 || meanActiveHour < 4.5);
  if (group == 'owls' || isNightHour || _nocturnalPattern.hasMatch(common)) {
    ids.add('nocturnal');
  }

  // Return in canonical display order (taxonomic group first, then context tags).
  final ordered = <BirdTag>[];
  for (final t in allBirdTags) {
    if (!t.isContext && ids.contains(t.id)) ordered.add(t);
  }
  for (final t in allBirdTags) {
    if (t.isContext && ids.contains(t.id)) ordered.add(t);
  }
  return ordered;
}

/// Returns whether a species matches a single selected [tagId].
bool speciesMatchesTag({
  required String tagId,
  required String sci,
  required String common,
  SpeciesTrait? trait,
  double? likelihoodToday,
  bool heardByMe = false,
  double? meanActiveHour,
}) {
  return speciesMatchesTags(
    tagIds: {tagId},
    sci: sci,
    common: common,
    trait: trait,
    likelihoodToday: likelihoodToday,
    heardByMe: heardByMe,
    meanActiveHour: meanActiveHour,
  );
}

/// Returns whether a species matches a multi-selected set of [tagIds].
///
/// Context tags (`likely`, `heard`, `nocturnal`) **combine with AND** (narrowing
/// results), while taxonomic group tags (`raptors`, `owls`, `finches`, …)
/// **combine with OR** (union) and intersect with any selected context tags.
/// For example: `{raptors, owls, likely}` shows Raptors *or* Owls that are
/// likely today.
bool speciesMatchesTags({
  required Set<String> tagIds,
  required String sci,
  required String common,
  SpeciesTrait? trait,
  double? likelihoodToday,
  bool heardByMe = false,
  double? meanActiveHour,
}) {
  if (tagIds.isEmpty) return true;
  final matched = {
    for (final t in tagsForSpecies(
      sci: sci,
      common: common,
      trait: trait,
      likelihoodToday: likelihoodToday,
      heardByMe: heardByMe,
      meanActiveHour: meanActiveHour,
    ))
      t.id,
  };
  final contextSelected = <String>[];
  final groupSelected = <String>[];
  for (final id in tagIds) {
    final tag = birdTagById(id);
    if (tag?.isContext ?? false) {
      contextSelected.add(id);
    } else {
      groupSelected.add(id);
    }
  }
  for (final id in contextSelected) {
    if (!matched.contains(id)) return false;
  }
  if (groupSelected.isNotEmpty && !groupSelected.any(matched.contains)) {
    return false;
  }
  return true;
}
