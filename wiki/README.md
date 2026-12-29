# Wiki source

These files are the source for the GitHub wiki, kept **in the repository** so
they are version-controlled, reviewed in pull requests and cannot silently drift
from the code — matching the pattern used in iHymns.

`docs/` remains the authoritative technical documentation. These pages are an
orientation layer over it and must not restate technical detail: a second copy
of a fact is a second thing to get wrong.

## Publishing

GitHub provides **no API for creating a wiki's first page**, so the wiki must be
initialised once by hand:

1. Open <https://github.com/MWBMPartners/CloudMapped/wiki> and create any page.
2. Then publish from here:

```bash
scripts/publish-wiki.sh
```

Subsequent updates need no manual step.
