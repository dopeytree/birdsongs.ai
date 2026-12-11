# Bat Plate Generation Prompts (21 BSG-BAT Species)

> **Update:** All 21 species were subsequently generated directly as true RGBA transparent PNGs (requesting `.png` with alpha transparency rather than `.jpg`), bundled under `assets/plates/bats/` as `<common_name>_(<genus_species>).png`, and credited to **Dr. Rose Pipistrelle** in `lib/native/plate_library.dart`.

## Background & Why We Built These Prompts

1. **No decent ready-made bat cutouts existed:** Fugleramme (`arnegiacomo/fugleramme`) only covers birds, and Wikimedia Commons bat plates are often multi-bat scenes, tight crops, or missing altogether for 8 of the 21 BSG-BAT species.
2. **Verification board built:** To audit all 21 species side-by-side against real-world iNaturalist photos, we built [`build/bat-plates/index.html`](file:///Users/ed/@git_projects/birdsongs.ai/build/bat-plates/index.html) (backed by [`catalog.json`](file:///Users/ed/@git_projects/birdsongs.ai/build/bat-plates/catalog.json)).
3. **Antigravity `.jpg` vs `.png` discovery:** Early Antigravity runs output opaque `.jpg` files (no alpha transparency), so we prepared this self-contained Banana 3 prompt pack for Google Gemini web (<https://gemini.google.com/u/1/app/b259ae59f4888cb6?pageId=none>) using the embedded web URLs — and also discovered that prompting Antigravity explicitly for a tightly cropped transparent `.png` produces genuine `RGBA` transparent PNGs directly.

- **Final bundled directory:** `assets/plates/bats/`
- **Final filename convention:** `<common_name>_(<genus_species>).png` (Fugleramme `<genus-species>` slug also noted on each entry).

---

### 1. Barbastelle (*Barbastella barbastellus*) — UK · Save as `01_barbastelle_barbastella_barbastellus.png` (`barbastella-barbastellus`)
```text
Source vintage plate: https://commons.wikimedia.org/wiki/File:Synotus_barbastellus_-_1700-1880_-_Print_-_Iconographia_Zoologica_-_Special_Collections_University_of_Amsterdam_-_UBA01_IZ20800095.tif

Cleanly isolate and cut out ONLY the single flying Barbastelle bat (Mopsfledermaus, Synotus barbastellus) from the top engraving of this vintage plate. Preserve the exact bat from the engraving — its spread leathery wings, distinct short broad pug-like face with ears joined across the forehead, dark furred body, tiny clawed hind feet, and triangular tail membrane — keeping the fine 19th-century engraving linework with subtle warm charcoal-sepia shading. Completely remove the sky hatching, the crescent moon, the village rooftops, the trees, the border, the German caption, and the lower sketches. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no fake checkerboard pattern, no shadow, no border, no text).
```

---

### 2. Northern bat (*Eptesicus nilssonii*) — AI · Save as `02_northern_bat_eptesicus_nilssonii.png` (`eptesicus-nilssonii`)
```text
Anatomical reference photo: https://inaturalist-open-data.s3.amazonaws.com/photos/2081656/medium.jpg
Painting style reference (Thorburn British Mammals): https://upload.wikimedia.org/wikipedia/commons/e/e5/British_mammals_%28Pl._4%29_BHL48418534.jpg

Create a highly accurate 19th-century hand-coloured natural-history plate cutout (in the exact painterly lithograph style of Archibald Thorburn's British Mammals in the second link) of the Northern bat (Eptesicus nilssonii) shown in the first photograph. Match the exact anatomy and markings in the photograph: dark blackish-brown fur on the back with distinctive golden-yellow hair tips across the shoulders and back, pale yellowish-buff throat and belly, dark blackish-brown bare muzzle, short broad rounded dark ears, and dark brown-black folded leathery mammalian bat wings (strictly mammalian bat anatomy, NO feathers, NO bird parts). Completely remove all wood and background — isolate ONLY the single resting bat cleanly with crisp fur and wing contours. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no bark, no watercolour wash, no fake checkerboard pattern, no shadow, no border, no text, no signature).
```

---

### 3. Serotine (*Eptesicus serotinus*) — UK · Save as `03_serotine_eptesicus_serotinus.png` (`eptesicus-serotinus`)
```text
Source vintage plate: https://upload.wikimedia.org/wikipedia/commons/e/e5/British_mammals_%28Pl._4%29_BHL48418534.jpg

Cleanly isolate and cut out ONLY the upper-left flying Serotine bat (Eptesicus serotinus, banked with its dark wings curved downward) from this Archibald Thorburn British Mammals Pl. 4 vintage plate. Preserve the exact brushwork, warm chestnut-brown dorsal fur, pale underside, dark ears, and dark grey-brown leathery wings of that upper-left bat faithfully. Completely remove the blue-and-cream sky background, the flying beetle below it, the second bat on the lower right (Leisler's bat), the artist signature, the bottom captions, "Pl. 4.", and the dark brown mount frame. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no sky wash, no fake checkerboard pattern, no shadow, no border, no text).
```

---

### 4. Savi's pipistrelle (*Hypsugo savii*) — AI · Save as `04_savis_pipistrelle_hypsugo_savii.png` (`hypsugo-savii`)
```text
Anatomical reference photo: https://inaturalist-open-data.s3.amazonaws.com/photos/6156924/medium.jpeg
Painting style reference (Thorburn British Mammals): https://upload.wikimedia.org/wikipedia/commons/e/e5/British_mammals_%28Pl._4%29_BHL48418534.jpg

Create a highly accurate 19th-century hand-coloured natural-history plate cutout (in the exact painterly lithograph style of Archibald Thorburn's British Mammals in the second link) of a full-body Savi's pipistrelle bat (Hypsugo savii) based on the real-world reference photograph in the first link. Match the exact distinguishing anatomy and markings of Hypsugo savii: jet-black bare muzzle and face, broad rounded jet-black ears with transverse ridges and a short blunt tragus, rich warm golden-amber / chestnut-brown dorsal fur with darker hair bases, sharply contrasting pale cream-white throat, cheeks, and belly, and dark blackish-brown leathery mammalian bat wings (strictly mammalian bat anatomy, NO feathers, NO bird parts). Show the full bat in graceful banked mid-flight (mouth closed or naturally slightly open, not exaggerated). Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no bark, no watercolour wash, no fake checkerboard pattern, no shadow, no border, no caption, no signature).
```

---

### 5. Common bent-wing (*Miniopterus schreibersii*) — Save as `05_common_bent_wing_miniopterus_schreibersii.png` (`miniopterus-schreibersii`)
```text
Source vintage plate: https://upload.wikimedia.org/wikipedia/commons/d/d8/Miniopterus_schreibersii_dasythrix.jpg

Cleanly isolate and cut out ONLY the upper spread-winged Common bent-wing bat (Miniopterus schreibersii, dorsal view with long narrow pointed wings spread wide and rounded tail membrane) from this vintage lithograph plate. Preserve the exact top figure — its long narrow bent-wing silhouette, fine 19th-century charcoal-graphite lithograph shading, short rounded ears, furred back, clawed hind feet, and full tail membrane — faithfully. Completely remove the second bat in the lower right corner. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no fake checkerboard pattern, no shadow, no border, no text).
```

---

### 6. Alcathoe bat (*Myotis alcathoe*) — UK · AI · Save as `06_alcathoe_bat_myotis_alcathoe.png` (`myotis-alcathoe`)
```text
Anatomical reference photo: https://inaturalist-open-data.s3.amazonaws.com/photos/14846217/medium.jpeg
Painting style reference (Thorburn British Mammals): https://upload.wikimedia.org/wikipedia/commons/e/e5/British_mammals_%28Pl._4%29_BHL48418534.jpg

Create a highly accurate 19th-century hand-coloured natural-history plate cutout (in the exact painterly lithograph style of Archibald Thorburn's British Mammals in the second link) of the tiny Alcathoe bat (Myotis alcathoe) shown in the first photograph. Match the exact anatomy, compact tiny proportions, and markings in the photograph: fluffy smoky greyish-brown to warm brown dorsal fur, paler greyish-buff belly, small delicate face with pinkish-brown skin around the eyes and short muzzle, short-to-medium rounded-oval dark greyish-brown ears with slightly paler inner base, and very dark blackish-brown folded leathery mammalian wings and tail membrane (strictly mammalian bat anatomy, NO feathers, NO bird parts). Completely remove all mossy tree bark and background — isolate ONLY the single resting bat cleanly with crisp fur and wing contours. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no bark, no watercolour wash, no fake checkerboard pattern, no shadow, no border, no caption, no signature).
```

---

### 7. Cryptic myotis (*Myotis crypticus*) — AI · Save as `07_cryptic_myotis_myotis_crypticus.png` (`myotis-crypticus`)
```text
Anatomical reference photo: https://inaturalist-open-data.s3.amazonaws.com/photos/44722710/medium.jpg
Painting style reference (Thorburn British Mammals): https://upload.wikimedia.org/wikipedia/commons/4/4c/British_mammals_%28Pl._5%29_BHL48418526.jpg

Create a highly accurate 19th-century hand-coloured natural-history plate cutout (in the exact painterly lithograph style of Archibald Thorburn's British Mammals in the second link) of a full-body Cryptic myotis bat (Myotis crypticus, Natterer's-bat complex) based on the real-world reference photograph in the first link. Match the exact distinguishing anatomy and markings in the photograph: bare reddish-pink / terracotta-pink face and snout, small dark eyes, long narrow pointed translucent-brownish ears curving slightly outward with a long slender pointed tragus, warm medium greyish-brown / tawny-brown fluffy dorsal fur, sharply contrasting bright pale silvery-white throat, cheeks, and belly, and dark blackish-brown leathery mammalian bat wings (strictly mammalian bat anatomy, NO feathers, NO bird parts). Show the full bat cleanly isolated in graceful banked flight (completely removing all rock and lichen). Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no rock/bark, no watercolour wash, no fake checkerboard pattern, no shadow, no border, no caption, no signature).
```

---

### 8. Daubenton's bat (*Myotis daubentonii*) — UK · Save as `08_daubentons_bat_myotis_daubentonii.png` (`myotis-daubentonii`)
```text
Source vintage plate: https://upload.wikimedia.org/wikipedia/commons/4/4c/British_mammals_%28Pl._5%29_BHL48418526.jpg

Cleanly isolate and cut out ONLY the single flying Daubenton's bat (Myotis daubentonii) in the centre-right of this Archibald Thorburn British Mammals Pl. 5 vintage plate — the bat skimming low over the water facing left with its dark wings arched downward and hind feet trailing. Preserve the exact Thorburn brushwork, warm dark brown dorsal fur, dark ears, trailing clawed feet, and dark grey-brown leathery wings of that single centre-right flying bat faithfully. Completely remove the water surface, the dark water reflection underneath it, the floating white feather, the second Daubenton's bat clinging to the rock at top-right, the rock/foliage, BOTH Natterer's bats on the left side of the plate, the artist signature, the bottom captions, "Pl. 5.", and the brown mount frame. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no background wash, no reflection, no fake checkerboard pattern, no shadow, no border, no text).
```

---

### 9. Leisler's bat (*Nyctalus leisleri*) — UK · Save as `09_leislers_bat_nyctalus_leisleri.png` (`nyctalus-leisleri`)
```text
Source vintage plate: https://upload.wikimedia.org/wikipedia/commons/e/e5/British_mammals_%28Pl._4%29_BHL48418534.jpg

Cleanly isolate and cut out ONLY the lower-right flying Leisler's bat (Nyctalus leisleri, flying with spread wings and rich chestnut-brown fur, directly above the "Leisler's Bat." caption) from this Archibald Thorburn British Mammals Pl. 4 vintage plate. Preserve the exact Thorburn brushwork, rich warm reddish-brown fur, short rounded ears, clawed feet, and dark brownish-grey leathery wings of that lower-right Leisler's bat faithfully. Completely remove the upper-left Serotine bat, the flying beetle, the blue-and-cream sky wash, the artist signature, the bottom captions, "Pl. 4.", and the dark brown mount frame. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no background wash, no fake checkerboard pattern, no shadow, no border, no text).
```

---

### 10. Noctule (*Nyctalus noctula*) — UK · Save as `10_noctule_nyctalus_noctula.png` (`nyctalus-noctula`)
```text
Source vintage plate: https://upload.wikimedia.org/wikipedia/commons/8/8f/British_mammals_%28Pl._3%29_BHL48418539.jpg

Cleanly isolate and cut out ONLY the large flying Noctule bat on the right side of this Archibald Thorburn British Mammals Pl. 3 vintage plate (the golden-chestnut bat with its dark wings swept diagonally up-left and down-right, above the right-hand "Noctule." caption). Preserve the exact Thorburn brushwork, rich golden-brown fur, dark short rounded ears, clawed feet, and dark grey-brown leathery wings faithfully. Completely remove the smaller flying Pipistrelle at upper-left, the crouching Noctule on the mossy branch at lower-left, the blue-and-cream sky wash, the artist signature, the bottom captions, "Pl. 3.", and the brown mount frame. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no wash, no fake checkerboard pattern, no shadow, no border, no text).
```

---

### 11. Kuhl's pipistrelle (*Pipistrellus kuhlii*) — Save as `11_kuhls_pipistrelle_pipistrellus_kuhlii.png` (`pipistrellus-kuhlii`)
```text
Source vintage plate: https://commons.wikimedia.org/wiki/File:Vespertilio_kuhlii_-_1700-1880_-_Print_-_Iconographia_Zoologica_-_Special_Collections_University_of_Amsterdam_-_UBA01_IZ20800165.tif

Cleanly isolate and cut out ONLY the main spread-winged Kuhl's pipistrelle bat (dorsal view, wings fully spread) from this 19th-century natural-history plate. Preserve the exact fine engraving/lithograph linework, pale buff-grey furred back, short rounded ears, clawed hind feet, triangular tail membrane, and finely veined grey-brown wings faithfully. Completely remove the small head sketch labelled "6" at lower-right, the small "5" near the left shoulder, the rectangular plate border, all handwritten margin notes, and all aged cream/foxed paper background. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no fake checkerboard pattern, no shadow, no border, no text).
```

---

### 12. Nathusius' pipistrelle (*Pipistrellus nathusii*) — UK · AI · Save as `12_nathusius_pipistrelle_pipistrellus_nathusii.png` (`pipistrellus-nathusii`)
```text
Anatomical reference photo: https://inaturalist-open-data.s3.amazonaws.com/photos/527742346/medium.jpg
Painting style reference (Thorburn British Mammals): https://upload.wikimedia.org/wikipedia/commons/8/8f/British_mammals_%28Pl._3%29_BHL48418539.jpg

Create a highly accurate 19th-century hand-coloured natural-history plate cutout (in the exact painterly lithograph style of Archibald Thorburn's British Mammals in the second link) of the Nathusius' pipistrelle bat (Pipistrellus nathusii) shown in the first photograph. Match the exact anatomy and markings in the photograph: rich warm chestnut-brown, slightly shaggy dorsal fur, paler yellowish-brown throat and belly, dark greyish-brown bare muzzle and face, small dark rounded-triangular ears, dark greyish-brown folded leathery mammalian bat wings, and small clawed hind foot (strictly mammalian bat anatomy, NO feathers, NO bird parts). Completely remove the black cloth and dark background — isolate ONLY the single resting bat cleanly with crisp fur and wing contours. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no cloth/bark, no watercolour wash, no fake checkerboard pattern, no shadow, no border, no text, no signature).
```

---

### 13. Common pipistrelle (*Pipistrellus pipistrellus*) — UK · Save as `13_common_pipistrelle_pipistrellus_pipistrellus.png` (`pipistrellus-pipistrellus`)
```text
Source vintage plate: https://upload.wikimedia.org/wikipedia/commons/8/8f/British_mammals_%28Pl._3%29_BHL48418539.jpg

Cleanly isolate and cut out ONLY the smaller flying Common pipistrelle bat at the upper-left of this Archibald Thorburn British Mammals Pl. 3 vintage plate (the small dark reddish-brown bat flying with spread dark wings above the branch). Preserve the exact Thorburn brushwork, dark russet-brown fur, tiny dark face and ears, and dark grey-brown leathery wings of that upper-left bat faithfully. Completely remove the large flying Noctule on the right, the crouching Noctule on the mossy branch at lower-left, the green foliage/sky wash, the artist signature, the bottom captions, "Pl. 3.", and the brown mount frame. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no wash, no fake checkerboard pattern, no shadow, no border, no text).
```

---

### 14. Soprano pipistrelle (*Pipistrellus pygmaeus*) — UK · AI · Save as `14_soprano_pipistrelle_pipistrellus_pygmaeus.png` (`pipistrellus-pygmaeus`)
```text
Anatomical reference photo: https://inaturalist-open-data.s3.amazonaws.com/photos/527741938/medium.jpg
Painting style reference (Thorburn British Mammals): https://upload.wikimedia.org/wikipedia/commons/8/8f/British_mammals_%28Pl._3%29_BHL48418539.jpg

Create a highly accurate 19th-century hand-coloured natural-history plate cutout (in the exact painterly lithograph style of Archibald Thorburn's British Mammals in the second link) of the tiny Soprano pipistrelle bat (Pipistrellus pygmaeus) shown in the first photograph. Match the exact anatomy and distinctive warm colouration in the photograph: bright warm sandy-ginger / golden-tan dorsal fur (distinctly paler and warmer than a dark Common pipistrelle), pale buff throat and chest, slightly paler warm pinkish-brown face and short muzzle, small dark triangular-rounded ears, and dark blackish-brown folded leathery mammalian bat wings with thumb claws (strictly mammalian bat anatomy, NO feathers, NO bird parts). Completely remove the black cloth and dark background — isolate ONLY the single resting bat cleanly with crisp fur and wing contours. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no cloth/bark, no watercolour wash, no fake checkerboard pattern, no shadow, no border, no text, no signature).
```

---

### 15. Brown long-eared bat (*Plecotus auritus*) — UK · Save as `15_brown_long_eared_bat_plecotus_auritus.png` (`plecotus-auritus`)
```text
Source vintage plate: https://commons.wikimedia.org/wiki/File:Plecotus_auritus_-_1700-1880_-_Print_-_Iconographia_Zoologica_-_Special_Collections_University_of_Amsterdam_-_UBA01_IZ20800085.tif

Cleanly isolate and cut out ONLY the upper flying Brown long-eared bat (Plecotus auritus, with its enormous translucent ribbed ears, warm rufous-brown furry body, and wide grey-brown wings spread across the top half) from this 19th-century hand-coloured Macgillivray/Lizars engraving. Preserve the exact fine hand-coloured engraving linework, translucent ribbed long ears, warm chestnut-brown fur, pink forearms, clawed feet, and slate-grey wings faithfully. Completely remove the second crawling bat on the lower-left cliff, the tiny distant flying bat, the rocky cliffs, the ruined castle landscape, "PLATE 3.", the handwritten top/bottom notes, and all aged cream paper background. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no fake checkerboard pattern, no shadow, no border, no text).
```

---

### 16. Grey long-eared bat (*Plecotus austriacus*) — UK · AI · Save as `16_grey_long_eared_bat_plecotus_austriacus.png` (`plecotus-austriacus`)
```text
Anatomical reference photo: https://static.inaturalist.org/photos/252687900/medium.jpeg
Painting style reference (Thorburn British Mammals): https://upload.wikimedia.org/wikipedia/commons/8/8f/British_mammals_%28Pl._3%29_BHL48418539.jpg

Create a highly accurate 19th-century hand-coloured natural-history plate cutout (in the exact painterly lithograph style of Archibald Thorburn's British Mammals in the second link) of the Grey long-eared bat (Plecotus austriacus) shown in the first photograph. Match the exact distinguishing anatomy and cool colouration of Plecotus austriacus in the photograph (distinct from the warmer Brown long-eared bat): cool ash-grey / smoky grey-brown dorsal fur, pale whitish-grey throat and chest, distinctive dark sooty facial mask around the small dark eyes and dark brownish-pink muzzle, enormous wide translucent greyish-brown ribbed ears joined across the forehead with large tall tragi, and dark blackish-brown folded leathery mammalian bat wings (strictly mammalian bat anatomy, NO feathers, NO bird parts). Completely remove the white wall/stone background — isolate ONLY the single resting bat cleanly with crisp fur, ear, and wing contours. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no wall/rock, no watercolour wash, no fake checkerboard pattern, no shadow, no border, no text, no signature).
```

---

### 17. Mediterranean horseshoe (*Rhinolophus euryale*) — AI · Save as `17_mediterranean_horseshoe_rhinolophus_euryale.png` (`rhinolophus-euryale`)
```text
Anatomical reference photo: https://inaturalist-open-data.s3.amazonaws.com/photos/565852290/medium.jpg
Painting style reference (Thorburn British Mammals): https://upload.wikimedia.org/wikipedia/commons/8/8f/British_mammals_%28Pl._3%29_BHL48418539.jpg

Create a highly accurate 19th-century hand-coloured natural-history plate cutout (in the exact painterly lithograph style of Archibald Thorburn's British Mammals in the second link) of a full-body Mediterranean horseshoe bat (Rhinolophus euryale) based on the real-world reference photograph in the first link. Match the exact distinguishing anatomy and colouration of Rhinolophus euryale: delicate pinkish-flesh horseshoe-shaped noseleaf with a pointed upper lancet, very large broad pointed translucent greyish-brown ears with fine veins and NO tragus, soft fluffy warm buffy-fawn / pinkish-grey-brown dorsal fur, pale creamy-white throat and chest, and dark greyish-brown leathery mammalian bat wings (strictly mammalian bat anatomy, NO feathers, NO bird parts). Show the full bat either in graceful mid-flight with broad rounded horseshoe-bat wings spread or resting cleanly with folded wings, showing the horseshoe noseleaf and huge pointed ears clearly. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no bark/rock, no watercolour wash, no fake checkerboard pattern, no shadow, no border, no text, no signature).
```

---

### 18. Greater horseshoe (*Rhinolophus ferrumequinum*) — UK · Save as `18_greater_horseshoe_rhinolophus_ferrumequinum.png` (`rhinolophus-ferrumequinum`)
```text
Source vintage plate: https://commons.wikimedia.org/wiki/File:Rhinolophus_ferrum_equinum_-_1700-1880_-_Print_-_Iconographia_Zoologica_-_Special_Collections_University_of_Amsterdam_-_UBA01_IZ20700139.tif

Cleanly isolate and cut out ONLY the single flying Greater horseshoe bat (Rhinolophus ferrumequinum, with warm brown body, slate-grey spread wings, horseshoe noseleaf, pointed ears, and clawed hind feet) from the upper portion of this 19th-century hand-coloured Macgillivray/Lizars engraving. Preserve the exact fine engraving linework, hand-coloured warm brown fur, pinkish wing bones, and dark slate-grey wings faithfully. Completely remove the ruined stone tower, the setting sun, the trees, hills, sky clouds, "PLATE I.", "THE GREATER HORSE-SHOE BAT.", artist signatures, all handwritten margin notes, and all aged cream/foxed paper background. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no fake checkerboard pattern, no shadow, no border, no text).
```

---

### 19. Lesser horseshoe (*Rhinolophus hipposideros*) — UK · Save as `19_lesser_horseshoe_rhinolophus_hipposideros.png` (`rhinolophus-hipposideros`)
```text
Source vintage plate: https://upload.wikimedia.org/wikipedia/commons/3/34/A_history_of_British_mammals_%28Plate_XX%29_%286383355143%29.jpg

Cleanly isolate and cut out ONLY the single flying Lesser horseshoe bat at the lower centre-left of this Barrett-Hamilton "A History of British Mammals" Plate XX vintage illustration (the bat in flight facing right with its broad rounded dark wings spread). Preserve the exact 19th-century lithograph shading, fine fur highlights on its back, pointed ears, and broad dark leathery wings faithfully. Completely remove the two hanging bats suspended from the ceiling above, the brick stone wall, the arched window, the dark cave ceiling, the rectangular border, "PLATE XX.", the bottom caption, and all aged cream paper background. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no fake checkerboard pattern, no shadow, no border, no text).
```

---

### 20. European free-tailed bat (*Tadarida teniotis*) — UK · Save as `20_european_free_tailed_bat_tadarida_teniotis.png` (`tadarida-teniotis`)
```text
Source vintage plate: https://upload.wikimedia.org/wikipedia/commons/c/c8/Die_S%C3%A4ugthiere_in_Abbildungen_nach_der_Natur%2C_mit_Beschreibungen_%28Suppl.%2C_Plate_LXI.A%29_%288548813256%29.jpg

Cleanly isolate and cut out ONLY the middle full-body spread-winged European free-tailed bat (Dinops Cestoni / Tadarida teniotis, shown flying with wide narrow pointed wings, large forward-folded broad wrinkled ears, brown furred body, clawed hind feet, and long free tail projecting past the tail membrane) from this 19th-century hand-coloured plate. Preserve the exact fine hand-coloured engraving linework and warm brown-olive tones faithfully. Completely remove the top dorsal head study, the bottom side-profile head study, "Suppl.", "LXI. A", "Dinops Cestoni Savi.", artist signatures, and all aged yellow-cream paper background. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no fake checkerboard pattern, no shadow, no border, no text).
```

---

### 21. Parti-coloured bat (*Vespertilio murinus*) — UK (rare) · Save as `21_parti_coloured_bat_vespertilio_murinus.png` (`vespertilio-murinus`)
```text
Source vintage plate: https://commons.wikimedia.org/wiki/File:Vespertilio_discolor_-_1700-1880_-_Print_-_Iconographia_Zoologica_-_Special_Collections_University_of_Amsterdam_-_UBA01_IZ20800179.tif

Cleanly isolate and cut out ONLY the upper hand-coloured spread-winged Parti-coloured bat (Vespertilio discolor / Vespertilio murinus) from this 19th-century Kuhl engraving, AND naturally complete its cropped right wingtip symmetrically to match the exact shape, finger bones, warm brown shading, and fine engraving linework of its intact left wing. Preserve the exact 19th-century hand-coloured engraving style, frosted/parti-coloured dark brown dorsal fur, short broad ears, clawed hind feet, and triangular tail membrane faithfully. Completely remove the small floating head sketch on the left, the paper crease and stains, all handwritten German/Latin captions, the plate borders, and the entire lower uncoloured line-drawing sheet. Output as a tightly cropped PNG with a true transparent background (alpha transparency, auto-cut cleanly around the bat's silhouette like a Fugleramme museum specimen cutout — no white or cream background fill, no fake checkerboard pattern, no shadow, no border, no text).
```
