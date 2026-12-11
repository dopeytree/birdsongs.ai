import '../engine/taxonomy_canonicalizer.dart';
import 'station_filter.dart';

/// UK Birds of Conservation Concern 5 (Stanbury et al. 2021, + 2024 seabird addendum).
enum BoccStatus {
  red('BoCC5 Red list', 'Red list'),
  amber('BoCC5 Amber list', 'Amber list');

  const BoccStatus(this.label, this.shortLabel);
  final String label;
  final String shortLabel;
}

/// Indicator guilds used in UK statutory reporting (Defra / BNG / Woodland & Farmland Indices).
enum UkIndicatorGuild { farmland, woodland, wetland, seabird }

/// Conservation & legal protection summary for a UK species.
class ConservationInfo {
  const ConservationInfo({
    this.bocc,
    this.schedule1 = false,
    this.guilds = const {},
  });

  final BoccStatus? bocc;
  final bool schedule1;
  final Set<UkIndicatorGuild> guilds;
}

const Map<String, String> _conservationSynonyms = {
  'Carduelis chloris': 'Chloris chloris',
  'Carduelis cannabina': 'Linaria cannabina',
  'Carduelis flavirostris': 'Linaria flavirostris',
  'Acanthis cabaret': 'Acanthis flammea',
  'Dendrocopos minor': 'Dryobates minor',
  'Tetrao tetrix': 'Lyrurus tetrix',
  'Parus montanus': 'Poecile montanus',
  'Parus palustris': 'Poecile palustris',
  'Miliaria calandra': 'Emberiza calandra',
  'Philomachus pugnax': 'Calidris pugnax',
  'Oceanodroma leucorhoa': 'Hydrobates leucorhous',
  'Catharacta skua': 'Stercorarius skua',
  'Larus ridibundus': 'Chroicocephalus ridibundus',
  'Larus minutus': 'Hydrocoloeus minutus',
  'Larus melanocephalus': 'Ichthyaetus melanocephalus',
  'Sterna albifrons': 'Sternula albifrons',
  'Sterna sandvicensis': 'Thalasseus sandvicensis',
  'Anas penelope': 'Mareca penelope',
  'Anas strepera': 'Mareca strepera',
  'Anas querquedula': 'Spatula querquedula',
  'Anas clypeata': 'Spatula clypeata',
  'Regulus ignicapillus': 'Regulus ignicapilla',
  'Gulosus aristotelis': 'Phalacrocorax aristotelis',
  'Troglodytes troglodytes': 'Nannus troglodytes',
  'Emberiza schoeniclus': 'Schoeniclus schoeniclus',
  'Sylvia communis': 'Curruca communis',
  'Sylvia undata': 'Curruca undata',
  'Parus cristatus': 'Lophophanes cristatus',
  'Sterna caspia': 'Hydroprogne caspia',
  'Astur gentilis': 'Accipiter gentilis',
};

String _normalizeConservationSci(String sci) {
  final canon = TaxonomyCanonicalizer.canonical(sci.trim());
  return _conservationSynonyms[canon] ?? _conservationSynonyms[sci.trim()] ?? canon;
}

/// UK BoCC5 Red list (Stanbury et al. 2021 + September 2024 seabird addendum).
const Set<String> ukBocc5Red = {
  // Garden, farmland & woodland Red-listed birds
  'Apus apus', // Common Swift (2021)
  'Delichon urbicum', // Common House Martin (2021)
  'Chloris chloris', // Greenfinch (2021)
  'Passer domesticus', // House Sparrow
  'Passer montanus', // Tree Sparrow
  'Sturnus vulgaris', // Starling
  'Turdus viscivorus', // Mistle Thrush
  'Turdus torquatus', // Ring Ouzel
  'Turdus pilaris', // Fieldfare
  'Cuculus canorus', // Cuckoo
  'Alauda arvensis', // Skylark
  'Linaria cannabina', // Linnet
  'Linaria flavirostris', // Twite
  'Emberiza citrinella', // Yellowhammer
  'Emberiza calandra', // Corn Bunting
  'Emberiza cirlus', // Cirl Bunting
  'Streptopelia turtur', // Turtle Dove
  'Perdix perdix', // Grey Partridge
  'Lyrurus tetrix', // Black Grouse
  'Tetrao urogallus', // Capercaillie
  'Lagopus muta', // Ptarmigan (2021)
  'Crex crex', // Corncrake
  'Muscicapa striata', // Spotted Flycatcher
  'Luscinia megarhynchos', // Nightingale
  'Phylloscopus sibilatrix', // Wood Warbler
  'Locustella naevia', // Grasshopper Warbler
  'Locustella luscinioides', // Savi's Warbler
  'Poecile montanus', // Willow Tit
  'Poecile palustris', // Marsh Tit
  'Dryobates minor', // Lesser Spotted Woodpecker
  'Anthus trivialis', // Tree Pipit
  'Motacilla flava', // Yellow Wagtail
  'Saxicola rubetra', // Whinchat
  'Coccothraustes coccothraustes', // Hawfinch
  'Acanthis flammea', // Lesser Redpoll
  'Lanius collurio', // Red-backed Shrike
  // Waders, raptors & wildfowl
  'Vanellus vanellus', // Lapwing
  'Numenius arquata', // Curlew
  'Numenius phaeopus', // Whimbrel
  'Scolopax rusticola', // Woodcock
  'Limosa limosa', // Black-tailed Godwit
  'Calidris alpina', // Dunlin (2021)
  'Calidris maritima', // Purple Sandpiper (2021)
  'Calidris pugnax', // Ruff
  'Charadrius morinellus', // Dotterel
  'Charadrius hiaticula', // Ringed Plover
  'Phalaropus lobatus', // Red-necked Phalarope
  'Circus cyaneus', // Hen Harrier
  'Circus pygargus', // Montagu's Harrier (2021)
  'Falco columbarius', // Merlin
  'Cygnus columbianus', // Bewick's Swan (2021)
  'Aythya ferina', // Pochard
  'Aythya marila', // Scaup
  'Bucephala clangula', // Goldeneye (2021)
  'Clangula hyemalis', // Long-tailed Duck
  'Melanitta nigra', // Common Scoter
  'Melanitta fusca', // Velvet Scoter
  'Mergellus albellus', // Smew (2021)
  'Anser albifrons', // European White-fronted Goose
  'Podiceps auritus', // Slavonian Grebe
  'Podiceps grisegena', // Red-necked Grebe
  // Seabirds (incl. Sept 2024 addendum)
  'Puffinus mauretanicus', // Balearic Shearwater
  'Hydrobates leucorhous', // Leach's Storm-petrel (2021/2024)
  'Rissa tridactyla', // Kittiwake
  'Larus argentatus', // Herring Gull
  'Larus canus', // Common Gull (2024)
  'Larus marinus', // Great Black-backed Gull (2024)
  'Sterna dougallii', // Roseate Tern
  'Sterna paradisaea', // Arctic Tern (2024)
  'Stercorarius parasiticus', // Arctic Skua
  'Stercorarius skua', // Great Skua (2024)
  'Fratercula arctica', // Puffin
};

/// UK BoCC5 Amber list (excluding species on Red).
const Set<String> ukBocc5Amber = {
  'Turdus philomelos', // Song Thrush (moved Red -> Amber in BoCC5)
  'Turdus iliacus', // Redwing
  'Nannus troglodytes', // Wren
  'Prunella modularis', // Dunnock
  'Pyrrhula pyrrhula', // Bullfinch
  'Strix aluco', // Tawny Owl
  'Asio flammeus', // Short-eared Owl
  'Falco tinnunculus', // Kestrel
  'Accipiter nisus', // Sparrowhawk (moved Green -> Amber in BoCC5)
  'Columba palumbus', // Woodpigeon
  'Columba oenas', // Stock Dove
  'Corvus frugilegus', // Rook
  'Anthus pratensis', // Meadow Pipit
  'Ficedula hypoleuca', // Pied Flycatcher (BoCC5: Red -> Amber)
  'Phylloscopus trochilus', // Willow Warbler
  'Curruca communis', // Common Whitethroat
  'Curruca undata', // Dartford Warbler
  'Acrocephalus schoenobaenus', // Sedge Warbler
  'Phoenicurus phoenicurus', // Common Redstart
  'Phoenicurus ochruros', // Black Redstart
  'Oenanthe oenanthe', // Northern Wheatear
  'Motacilla cinerea', // Grey Wagtail
  'Schoeniclus schoeniclus', // Reed Bunting
  'Cinclus cinclus', // Dipper
  'Gallinula chloropus', // Moorhen
  'Anas platyrhynchos', // Mallard
  'Anas crecca', // Teal
  'Anas acuta', // Pintail
  'Mareca penelope', // Wigeon
  'Mareca strepera', // Gadwall
  'Spatula clypeata', // Shoveler
  'Tadorna tadorna', // Shelduck
  'Cygnus cygnus', // Whooper Swan
  'Caprimulgus europaeus', // Nightjar
  'Coturnix coturnix', // Quail
  'Haematopus ostralegus', // Oystercatcher
  'Tringa totanus', // Redshank
  'Gallinago gallinago', // Snipe
  'Actitis hypoleucos', // Common Sandpiper
  'Pluvialis apricaria', // Golden Plover
  'Recurvirostra avosetta', // Avocet
  'Burhinus oedicnemus', // Stone-curlew
  'Chroicocephalus ridibundus', // Black-headed Gull
  'Larus fuscus', // Lesser Black-backed Gull
  'Sterna hirundo', // Common Tern
  'Sternula albifrons', // Little Tern
  'Thalasseus sandvicensis', // Sandwich Tern
  'Fulmarus glacialis', // Fulmar
  'Morus bassanus', // Gannet
  'Uria aalge', // Guillemot
  'Alca torda', // Razorbill
  'Phalacrocorax aristotelis', // Shag (2024 addendum: Red -> Amber)
  'Circus aeruginosus', // Marsh Harrier
  'Pandion haliaetus', // Osprey
  'Haliaeetus albicilla', // White-tailed Eagle (BoCC5: Red -> Amber)
  'Botaurus stellaris', // Bittern
  'Ixobrychus minutus', // Little Bittern (BoCC5: Amber)
};

/// Wildlife and Countryside Act 1981 Schedule 1 (Part I) specially protected birds.
const Set<String> ukSchedule1Species = {
  'Tyto alba',
  'Alcedo atthis',
  'Falco peregrinus',
  'Falco subbuteo',
  'Falco columbarius',
  'Milvus milvus',
  'Pandion haliaetus',
  'Haliaeetus albicilla',
  'Aquila chrysaetos',
  'Accipiter gentilis',
  'Pernis apivorus',
  'Circus aeruginosus',
  'Circus cyaneus',
  'Circus pygargus',
  'Bubo scandiacus',
  'Lullula arborea',
  'Cettia cetti',
  'Curruca undata',
  'Locustella luscinioides',
  'Regulus ignicapilla',
  'Lophophanes cristatus',
  'Panurus biarmicus',
  'Turdus iliacus',
  'Turdus pilaris',
  'Fringilla montifringilla',
  'Emberiza cirlus',
  'Plectrophenax nivalis',
  'Calcarius lapponicus',
  'Loxia curvirostra',
  'Loxia scotica',
  'Loxia pytyopsittacus',
  'Phoenicurus ochruros',
  'Luscinia svecica',
  'Pyrrhocorax pyrrhocorax',
  'Botaurus stellaris',
  'Ixobrychus minutus',
  'Platalea leucorodia',
  'Ardea purpurea',
  'Recurvirostra avosetta',
  'Burhinus oedicnemus',
  'Charadrius dubius',
  'Charadrius morinellus',
  'Limosa limosa',
  'Numenius phaeopus',
  'Tringa nebularia',
  'Tringa ochropus',
  'Tringa glareola',
  'Calidris maritima',
  'Calidris pugnax',
  'Calidris temminckii',
  'Phalaropus lobatus',
  'Crex crex',
  'Porzana porzana',
  'Tetrao urogallus',
  'Coturnix coturnix',
  'Cygnus columbianus',
  'Cygnus cygnus',
  'Bucephala clangula',
  'Aythya marila',
  'Clangula hyemalis',
  'Melanitta nigra',
  'Melanitta fusca',
  'Anas acuta',
  'Spatula querquedula',
  'Gavia stellata',
  'Gavia arctica',
  'Gavia immer',
  'Podiceps auritus',
  'Podiceps nigricollis',
  'Hydrobates leucorhous',
  'Sterna dougallii',
  'Sternula albifrons',
  'Chlidonias niger',
  'Hydrocoloeus minutus',
  'Ichthyaetus melanocephalus',
  'Merops apiaster',
  'Upupa epops',
  'Jynx torquilla',
  'Lanius collurio',
  'Oriolus oriolus',
  'Eremophila alpestris',
  'Certhia brachydactyla',
  'Serinus serinus',
  'Carpodacus erythrinus',
};

const Set<String> _farmlandGuild = {
  'Alauda arvensis',
  'Emberiza citrinella',
  'Emberiza calandra',
  'Linaria cannabina',
  'Perdix perdix',
  'Streptopelia turtur',
  'Passer montanus',
  'Sturnus vulgaris',
  'Chloris chloris',
  'Vanellus vanellus',
  'Corvus frugilegus',
  'Columba oenas',
  'Columba palumbus',
  'Falco tinnunculus',
  'Curruca communis',
  'Schoeniclus schoeniclus',
  'Motacilla flava',
};

const Set<String> _woodlandGuild = {
  'Poecile montanus',
  'Poecile palustris',
  'Dryobates minor',
  'Phylloscopus sibilatrix',
  'Phylloscopus trochilus',
  'Muscicapa striata',
  'Ficedula hypoleuca',
  'Luscinia megarhynchos',
  'Coccothraustes coccothraustes',
  'Pyrrhula pyrrhula',
  'Turdus philomelos',
  'Turdus viscivorus',
  'Strix aluco',
  'Accipiter nisus',
  'Nannus troglodytes',
  'Prunella modularis',
};

const Set<String> _wetlandGuild = {
  'Numenius arquata',
  'Vanellus vanellus',
  'Limosa limosa',
  'Gallinago gallinago',
  'Tringa totanus',
  'Haematopus ostralegus',
  'Alcedo atthis',
  'Botaurus stellaris',
  'Circus aeruginosus',
  'Acrocephalus schoenobaenus',
  'Anas platyrhynchos',
  'Anas crecca',
  'Mareca penelope',
  'Gallinula chloropus',
  'Motacilla cinerea',
};

BoccStatus? boccStatusOf(String sci) {
  final norm = _normalizeConservationSci(sci);
  if (norm.isEmpty) return null;
  if (ukBocc5Red.contains(norm)) return BoccStatus.red;
  if (ukBocc5Amber.contains(norm)) return BoccStatus.amber;
  return null;
}

bool isUkSchedule1(String sci) {
  final norm = _normalizeConservationSci(sci);
  return norm.isNotEmpty && ukSchedule1Species.contains(norm);
}

ConservationInfo? conservationStatusOf(String sci) {
  final norm = _normalizeConservationSci(sci);
  if (norm.isEmpty) return null;
  final bocc = boccStatusOf(norm);
  final sch1 = ukSchedule1Species.contains(norm);
  final guilds = <UkIndicatorGuild>{
    if (_farmlandGuild.contains(norm)) UkIndicatorGuild.farmland,
    if (_woodlandGuild.contains(norm)) UkIndicatorGuild.woodland,
    if (_wetlandGuild.contains(norm)) UkIndicatorGuild.wetland,
  };
  if (bocc == null && !sch1 && guilds.isEmpty) return null;
  return ConservationInfo(bocc: bocc, schedule1: sch1, guilds: guilds);
}

/// True when coordinates should be blurred on public exports (Schedule 1 birds and all bats).
bool isSensitiveLocationSpecies(
  String sci, {
  String common = '',
  String? modelType,
  String? classification,
}) =>
    isUkSchedule1(sci) ||
    isBatSpecies(
      sci,
      common: common,
      modelType: modelType,
      classification: classification,
    );
