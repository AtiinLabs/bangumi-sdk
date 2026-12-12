# Dataset attribution

The MIT license in `LICENSE` covers this SDK's source code. It does not relicense external datasets. No upstream dataset is bundled with this package; tests use synthetic data.

Mapping data loaded from the following projects is licensed under [Creative Commons Attribution 4.0 International (CC BY 4.0)](https://creativecommons.org/licenses/by/4.0/):

- **bangumi-data contributors** — [bangumi-data](https://github.com/bangumi-data/bangumi-data).
- **BangumiExtLinker contributors** — [BangumiExtLinker](https://github.com/Rhilip/BangumiExtLinker).
- **LinkPass888** — [bangumi-mal aggregate](https://linkpass888.github.io/bangumi-mal/), incorporating bangumi-data and BangumiExtLinker data.

The SDK transforms loaded data into indexes of direct catalog assertions and retains source revisions, explicit unmapped entries, and conflicting candidates. It does not infer identity from titles or create episode correspondences. An aggregate containing another dataset is not independent confirmation of that dataset's assertions.

Applications displaying or redistributing loaded mapping data must preserve applicable attribution, the license link, and notices of their own changes. Dataset attribution is available programmatically through `MappingDatasetMetadata` and each dataset's `MappingProvenance`. Source revisions selected by a caller or commit-bound URL are not cryptographic verification of downloaded bytes. No endorsement by dataset contributors is implied.
