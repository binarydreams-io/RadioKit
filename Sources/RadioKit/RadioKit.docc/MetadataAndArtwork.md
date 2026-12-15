# Metadata And Artwork

Use timed stream metadata and bounded remote artwork.

## Timed Metadata

RadioKit attaches an `AVPlayerItemMetadataOutput` to each player item.
The output accepts metadata formats that `AVPlayer` exposes, including common ICY timed metadata.

RadioKit checks the most recent timed group first. It prefers an ICY stream title or a title field within the group,
then looks for a string in `Artist - Title` format. If neither is available, it preserves the first readable string.
``RadioPlayer/rawMetadata`` contains the selected unparsed string.
RadioKit creates ``RadioSong`` only when that string contains `Artist - Title`.
It splits at the first separator and preserves later separators in the title.

When parsing fails, `rawMetadata` remains available and ``RadioPlayer/song`` becomes `nil`.
Switching streams clears both values and cancels outstanding metadata work for the previous item.

## Apple Music Enrichment

When Apple Music access is authorized, ``RadioSong`` searches the catalog with its artist and title.
It uses the first result as ``RadioSong/catalogSong`` and adopts that result's artwork when available.

The first result is not a verified identity match.
It can refer to another recording or another song with similar text.

Without authorization, parsed artist and title values remain available.
The host app owns the MusicKit capability, usage description, and authorization request.

## Artwork Loading

Station artwork comes from ``RadioStation/artworkURL``.
When a station logo is available, ``RadioPlayer/artwork`` keeps it visible until a song cover loads successfully.
If neither image is ready, the preferred artwork object still exposes its source URL.

``RadioArtwork`` accepts HTTP and HTTPS URLs without embedded user credentials.
Redirects must meet the same rule.
The host app's App Transport Security and local-network policy still apply.

The loader enforces these limits before it creates a platform image:

- 8 MiB for the response body.
- 4096 pixels for width or height.
- 16,777,216 total pixels.

The loader checks cached images, reads response data, and creates platform images off the main actor.
Releasing the artwork object cancels pending downloads. A failed refresh preserves a usable cached image.
The artwork object publishes the image, background color, and any supplied text colors through Observation.
