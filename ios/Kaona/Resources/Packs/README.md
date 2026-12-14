# Preset packs

Each folder here is one pack of presets shipped inside Kaona Lens. Kaona Pro
includes every pack; a pack can also be bought on its own.

The looks that come with Pro itself are not packs: they are in
`Resources/Looks`, among the built-in ones (see `LookCatalog.proIDs`).

    Packs/
      golden-hour/
        pack.json
        Golden Hour 01.xmp
        Golden Hour 02.xmp
        ...

`pack.json`:

    {
      "name": "Golden Hour",
      "summary": "Warm light, soft shadows",
      "productID": "com.lucasmoreau.kaona.pack.goldenhour",
      "version": 1
    }

Then create a non-consumable in-app purchase with the same product ID in App
Store Connect. Once Pro or the pack is bought, its presets are imported and
calibrated like any other. Raise `version` when the presets change so owners get the update.
Give the .xmp files names unique across packs: they become the looks' names.
