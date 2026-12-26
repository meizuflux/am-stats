# Research Methods Plan: Single-User Apple Music Listening History

**Scope:** Research-only methodological plan for one longitudinal Apple Music export (~174,000 playback end events over ~9 years; ~8,600 library entries; imperfect artist/genre joins; event timestamps with UTC offsets; play duration; end reasons including pause/scrub; shuffle/autoplay flags). No personal data were inspected, and no implementation, modeling, or training is performed here.

**Core constraint:** This is an **$N = 1$ observational time series** generated inside an evolving streaming client. Findings describe *one listener's observed playback under Apple Music's client/UI policies*, not population behavior or causal preference.

---

## 1. Known Evidence vs. Hypotheses

| Layer | Status | Statements & Basis |
| --- | --- | --- |
| **Given export facts** | Provided in brief (uninspected here) | One export, ~174k end events, ~9 years, ~8.6k library entries, imperfect artist/genre joins, UTC offsets, play durations, end reasons (incl. pause/scrub), shuffle/autoplay fields. |
| **Public empirical & methodological evidence** | Verified primary literature | Session timeouts are domain-dependent rather than universal constants (Halfaker et al., 2015; Jones & Klinkner, 2008). Streaming logs exhibit strong skip/repeat/autoplay dynamics (Brost et al., 2019; Montecchio et al., 2020; Anderson et al., 2014, 2020). Diurnal preference variation exists at population scale (Park et al., 2019). Non-random splitting causes severe temporal leakage (Roberts et al., 2017; Ji et al., 2023). Algorithmic feedback confounds offline data (Chaney et al., 2018; Schnabel et al., 2016). Simple co-occurrence/KNN/linear baselines frequently match or beat neural recommenders (Ludewig & Jannach, 2018; Dacrema et al., 2019; Steck, 2019). |
| **Apple Music CSV field semantics** | Unverified by official primary docs | Apple's public support site describes requesting personal data via `privacy.apple.com`, not a public field-level schema dictionary for `Apple Music Play Activity.csv`. Interpretations of specific enum values (e.g., pause, scrub, autoplay) are community-documented and must be verified empirically against event sequences, durations, and timestamps once data access is authorized. |
| **Hypotheses to test later (do not assume)** | Unproven for this user | (H1) Raw end events over-fragment single listens via pause/scrub/suspension emissions. (H2) Local time-of-day genre composition varies beyond exposure volume and playback mode. (H3) Preference and join coverage drift substantially over 9 years (e.g., catalog changes, client updates, autoplay rollout). (H4) Shuffle and autoplay materially alter genre mix and sequential transitions relative to manual playback. (H5) Within-library dense embeddings capture structure beyond recency, popularity, and session co-occurrence. |

---

## 2. First Question, Estimand, Validation & Leakage Controls

### One First Question
> **Do matched top-genre play rates (exposure-adjusted, holding total listening volume constant) vary across local time-of-day during non-shuffle, non-autoplay listening—and does that diurnal pattern survive sensitivity checks on segment/session definitions, temporal blocks, and missing artist/genre joins?**

*Why this question first:* It directly tests whether the headline descriptive phenomenon exists before fitting artist-level models or recommenders, uses coarse high-support genres to minimize sparsity and multiple testing, and isolates manual/organic playback from shuffle/autoplay confounding.

### Target Estimand
Let $G$ be a small, pre-specified set of top genres defined on the training period only (with an explicit `Other` bucket for lower-frequency matched genres, and a separate missingness audit for unmatched events). Over active non-shuffle, non-autoplay sessions $s$ binned or smoothed by local hour-of-day $h \in [0, 24)$ (derived from event UTC timestamp plus recorded UTC offset):

- **Primary estimand (cyclic rate ratio / conditional composition):** For each genre $g \in \{1, \dots, G\}$, the exposure-adjusted relative rate
  $$\text{RR}_g(h) = \frac{\mathbb{E}[Y_{s,g} \mid h, E_s, \text{mode}=\text{manual}, t] / E_s}{\text{daily geometric-mean rate of } g \text{ at time } t}$$
  where $Y_{s,g}$ is reconstructed play count (or total play duration in sensitivity analysis) of genre $g$ in session-hour cell $s$, $E_s$ is total matched manual exposure (plays or duration) in $s$, and $t$ indexes calendar period to account for drift.
- **Causal boundary:** This estimand is **associational**, not causal. Unobserved context (commute, work, sleep, device, social setting) covaries with local hour $h$.

### Validation Design
- **Contiguous temporal block validation (primary):** Split the 9-year timeline into contiguous blocks (e.g., rolling/expanding yearly or half-yearly origins) rather than random event splits (Roberts et al., 2017; Campos et al., 2014). Check whether the estimated cyclic diurnal curve direction and amplitude replicate out-of-time across later blocks.
- **Sensitivity grid (robustness):** Re-estimate across: (a) raw end events vs. stitched track plays; (b) 2–3 session gap thresholds (e.g., 15, 30, 60 min); (c) play count vs. play duration exposure; (d) manual-only vs. shuffle-included vs. autoplay-included strata; (e) matched-only vs. treating unmatched joins as an explicit stratum (plus checking whether unmatched rate varies by $h$ or $t$).
- **Uncertainty:** Cluster standard errors by session (or listening day) and verify with moving-block bootstrap over contiguous days/weeks (Künsch, 1989) to respect within-session and multi-day autocorrelation.

### Leakage Controls
1. **Strict global chronological cutoffs:** Follow timeline-respecting splits; never use random splits or leave-one-out schemes that train on future sessions (Ji et al., 2023).
2. **Purge boundary sessions:** Drop or assign wholly (by session start time) any session crossing a train/validation/test timestamp boundary so correlated within-session events never appear on both sides.
3. **Fit all data-dependent choices inside the training window only:** Freeze session-gap thresholds, top-$G$ genre sets, artist frequency cutoffs, smoothing degrees of freedom, scaling/normalization, and (later) popularity/recency/PMI tables strictly from past data.
4. **Flag unversioned library/metadata leakage:** A current ~8.6k library snapshot may contain later-edited genres, artists, or additions/removals. Record this as an irreducible historical-snapshot limitation unless dated metadata exist.

---

## 3. Actionable Plan

### Phase 1: Validate Segment vs. Play vs. Session Definitions
*Goal:* Prevent end-reason logging artifacts from inflating play counts, distorting skip rates, or corrupting sequence boundaries.

1. **Three-tier event hierarchy (conceptual):**
   - *Segment (raw end event):* One row terminated by natural end, skip, pause, scrub, suspension, app exit, or error.
   - *Play (reconstructed listen):* One or more contiguous segments of the same track identifier on the same device/context merged across brief pause/scrub/suspension gaps, summing active play duration.
   - *Session (listening burst):* A sequence of plays separated by inactivity gaps below a threshold $\tau$, optionally subdivided on sharp context switches (device, queue mode, shuffle/autoplay toggle).
2. **Inspect inter-event gap distributions (not fixed defaults):** Plot log-scale time gaps between consecutive end events stratified by `end reason` (pause, scrub, natural end, skip, app exit) and item match (same track vs. new track). Halfaker et al. (2015) show that user inter-activity times exhibit empirical regularities across domains (finding ~1 hour as a general rule-of-thumb in several web domains, contradicting an arbitrary 30-min norm); Jones & Klinkner (2008) show pure timeout heuristics miss within-session topic/intent boundaries.
3. **Audit duration & skip semantics:** Compare empirical play-duration distributions against track duration by end reason. Industry heuristics (e.g., 30 s / 50% scrobble norms on Spotify/Last.fm) and dataset definitions (e.g., multi-tier skip flags in Spotify MSSD, Brost et al., 2019; temporal skip curves, Montecchio et al., 2020) are reference points, not ground truth for Apple Music exports.
4. **Audit timestamps & UTC offsets:** Check distribution of UTC offsets over the 9 years for missing/zero sentinel values, DST transitions, travel jumps, and clock anomalies before computing local hour-of-day.
5. **Audit artist/genre join coverage:** Measure unmatched rates and ambiguous joins across years, hours-of-day, playback modes (shuffle/autoplay vs. manual), and library vs. non-library status. Differential join failure can bias downstream genre comparisons even if total event counts look clean.
6. **Boundary sanity audit & sensitivity lock:** Manually spot-check a small stratified sample of edge cases (rapid scrubs, pause-resume hours later, device handoffs, zero-duration events). Proceed to Phase 2 with one primary definition *plus* pre-specified alternative thresholds for sensitivity reporting.

*Exit gate:* Reconstructed play/session counts, duration totals, UTC-offset anomalies, and join-missingness tables are documented, and Phase 2 conclusions are designated to be checked for invariance across the threshold grid.

### Concrete session semantics and limitations (as implemented)

The following rules are the current conservative defaults in `amstats.ingestion.events` and `amstats.metrics.sessions`; they are descriptive geometry, not claims about intent or preference.

- **Segment:** one qualifying `PLAY_END`/`AUDIO` row with a finite positive integer duration, a valid UTC start and recorded integer offset within +/-14 hours. Rows failing timing or duration checks are excluded and audited separately; positive included plus excluded duration is conserved against qualifying input rows.
- **Stitch eligibility:** a continuity segment may extend the previous play only if *all* hold: both sides have the same known non-null track, same known non-null device, equal context (including both `None`), equal shuffle and autoplay flags (including both `None`), positive durations, no crossfade mark on either side, neither duration exceeds 24 h under default rules, the previous end reason is pause, scrub or suspension, and the gap `next.start_ms - (prev.start_ms + prev.duration_ms)` lies in `[0, stitch_seconds]` (`30 s` default; `0` disables stitching). Missing track/device never stitches; natural ends, skips, exits, errors, unknown reasons and overlaps never stitch; the chain is only with the immediately preceding play (an intervening track prevents stitching back).
- **Sessionization:** plays are ordered by `(start_ms, row)`; a new session starts on the first play, whenever device/context/shuffle/autoplay differ from the previous play, or when inactivity `first.start_ms - prev_last.start_ms - prev_last.duration_ms >= gap_minutes` (`30 min` default). Inactivity is measured from the previous play's last stitched segment end, so overlapping (unstitched) plays have negative inactivity and remain in the same session by default. Session ids start at 1 and increase monotonically.
- **Sensitivity and anomalies:** diagnostics recompute under 15/30/60 min session gaps, stitch `0/30 s`, `allow_crossfade`, `allow_scrub=False`, `allow_gt24h`, and exclusion of >24 h events. >24 h rows remain in the dataset (not capped or dropped) for the primary definition but cannot stitch; >7 d durations and over-media-duration excess are audited. Coverage-gap counts use merged half-open intervals `[start_ms, start_ms + duration_ms)`; touching intervals are not gaps, and gaps are counted only when strictly greater than 24 h, 7 d or 30 d. Cross-device overlap is per-device union time minus overall union time.
- **Offsets and dates:** timestamps are converted to UTC milliseconds using the recorded fixed offset only for local-date/local-hour derivation; no DST rules, timezone inference or travel reconstruction is applied. Daily Tracks artist fallback indexes by UTC date, not local date.
- **Conservation:** reconstruction retains every input segment row and its recorded duration exactly once; row and duration conservation are asserted in the report, including sensitivity variants except the explicitly labelled >24 h exclusion subset.

Limitations and unresolved questions: pause/scrub/suspension reasons are inferred from string tokens in an undocumented export field and must be validated empirically; a 30 s stitch gap and 30/60 min session gaps are policy defaults, not derived from this user's inter-event distribution; segments are not plays and missing rows are not proof of disinterest; crossfade and >24 h rules are conservative defaults with sensitivity variants; overlaps are not de-duplicated by default; fixed offsets do not capture DST or travel; the sensitivity grid still needs threshold selection (and a contemporaneous device/context handling rule) before downstream inference. Run synthetic regression tests in `analysis/tests/test_sessions.py` and `analysis/tests/test_events.py` before changing any rule. The inference protocol in `analysis/docs/inference-review.md` now supersedes this early plan: the primary mode is `AUTO_OFF` (shuffle either way), and the threshold grid there is pre-specified rather than pending.

---

### Phase 2:

### Phase 2: Classical Statistical Inference for Time-of-Day Preference
*Goal:* Test diurnal genre/artist preference honestly while controlling exposure, dependence, drift, sparsity, and multiplicity.

1. **Account for exposure (never analyze raw counts alone):**
   - Total listening volume varies strongly across hours of the day. Analyze genre counts with log exposure offset (Cameron & Trivedi, 2013), or model conditional shares as compositional/multinomial outcomes (Aitchison, 1982).
   - Overdispersion is expected in listening counts (e.g., album binges); default to negative binomial or quasi-Poisson over pure Poisson when checking count GLMs/GAMs.
2. **Separate playback mode (confounding by shuffle & autoplay):**
   - Shuffle and autoplay alter which tracks are surfaced and create feedback loops (Chaney et al., 2018; Anderson et al., 2020). Stratify or restrict the primary inference to manual/non-autoplay, non-shuffle sessions; analyze shuffle and autoplay separately as secondary strata rather than pooling blindly.
3. **Model circular time-of-day cleanly:**
   - Avoid discontinuous midnight boundaries. Use cyclic cubic regression splines over $[0, 24)$ in Generalized Additive Models (GAMs; Wood, 2017) or low-order harmonic (sine/cosine) terms as a parsimonious parametric baseline.
4. **Account for repeated sessions & serial dependence:**
   - Tracks within one session (especially album plays or queues) are strongly correlated; treating ~174k events as independent severely understates standard errors and inflates false positives.
   - Aggregate to the **session × hour** or **day × hour** level as the primary inferential unit, and use session/day cluster-robust variance or GEE (Liang & Zeger, 1986; Cameron, Gelbach & Miller, 2011), or GAMMs/GLMMs with session/day random effects and residual autocorrelation checks. Confirm key intervals with moving-block bootstrap across contiguous calendar blocks (Künsch, 1989).
5. **Account for 9-year temporal drift:**
   - Include calendar time (e.g., year/period fixed effects or smooth trend) and test a **time-of-day × calendar-time interaction** (e.g., tensor-product interaction in Wood, 2017) to distinguish stable circadian habits from transient multi-year phases or client changes (e.g., autoplay introduction).
   - Report period-by-period effect estimates alongside the pooled estimate.
6. **Handle sparsity & long-tail artists:**
   - For ~8.6k library tracks and many rare artists, sparse cells create separation and wildly unstable maximum likelihood estimates.
   - Split scope: run *confirmatory* tests on pre-specified high-support top genres (and optionally top-$K$ artists by training-period exposure only). For exploratory ranking across many artists, use empirical Bayes shrinkage (Efron, 2010) or Firth's penalized likelihood for sparse binary/logistic contrasts (Firth, 1993).
7. **Control multiple testing & report effect sizes:**
   - Pre-specify a single primary omnibus test family (e.g., cyclic time-of-day term per top genre). Control False Discovery Rate using Benjamini–Hochberg (1995) where test dependence is positive/weak, or the distribution-free Benjamini–Yekutieli (2001) adjustment under arbitrary dependence across correlated genres, hours, or artists.
   - Emphasize effect sizes (rate ratios, absolute share shifts in percentage points, confidence intervals) and out-of-time replication over raw $p$-values; at ~174k events, trivial differences can appear statistically significant.

*Note on external benchmarks:* Park et al. (2019) report diurnal and seasonal fluctuations in affective music attributes using large-scale multi-user streaming data. That provides context for plausibility, **not** proof that a single user's genre shares follow the same pattern.

---

### Phase 3 (Only Later): Within-Library Song Embeddings / Recommendation vs. Baselines
*Goal:* Avoid premature neural/embedding modeling on a small single-user library; benchmark against strong deterministic baselines under strict chronological splits.

**Structural reality:** With $N = 1$ listener and ~8.6k library entries, there is **no multi-user collaborative filtering signal**. Embeddings can only learn from *within-user sequential/session co-occurrence* (plus optional metadata/external audio features, if added later—note external features carry coverage/join biases).

#### Required Baseline Ladder (train strictly on past blocks, evaluate next-item / next-session-item ranking)
1. **Recency / Repeat-consumption baseline:** Rank by inverse time since last play (or exponentially decayed repeat frequency). Repeat consumption strongly governs music listening (Anderson et al., 2014).
2. **Global & time-decayed popularity:** Rank by past play count (overall and rolling window) to quantify how much accuracy comes purely from listening frequency.
3. **First-order Markov / item-item co-occurrence / Session-KNN:** Transition counts and cosine/Jaccard session-context similarity (SKNN / SR family). Ludewig & Jannach (2018) show simple nearest-neighbor heuristics frequently match or beat RNNs (e.g., GRU4Rec) in session-based next-item recommendation.
4. **Closed-form linear autoencoder (EASE) / sparse linear methods (SLIM):** Convex item-item models over the session-by-track matrix (Ning & Karypis, 2011; Steck, 2019). Fast, reproducible, and strong benchmarks against neural models (Dacrema et al., 2019).
5. **Candidate learned representations (only if justified below):**
   - *Implicit matrix factorization* over session-track confidence weights (Hu, Koren & Volinsky, 2008).
   - *Item2Vec / SGNS* over ordered manual sessions (Barkan & Koenigstein, 2016). **Key theoretical caveat:** Levy & Goldberg (2014) prove SGNS implicitly factorizes a shifted Pointwise Mutual Information (PMI) matrix—so on ~8.6k items from one user, Item2Vec should be compared directly against explicit smoothed-PMI + truncated SVD before treating neural training as adding anything new.

#### Offline Evaluation Pitfalls Specific to This Export
- **Algorithmic & UI confounding:** Training or evaluating on autoplay/shuffle logs rewards models that mimic Apple Music's queue/shuffle generator rather than user choice (Chaney et al., 2018; Schnabel et al., 2016). Evaluate on **manual/organic transitions separately** from shuffled/autoplayed streams, and stratify metrics into *repeat* vs. *novel-within-library* hits (since repeat-only accuracy hides cold/rare-track failures).
- **Album/order artifacts:** Consecutive tracks on the same album trivially inflate next-track scores; report metrics both including and excluding same-album sequential transitions (and same-artist transitions).
- **Metric suite:** Top-$K$ ranking metrics (Recall@$K$, MRR@$K$, NDCG@$K$) plus catalog coverage / diversity, compared across contiguous temporal test blocks using paired block-bootstrap intervals.

#### What Would Justify Training Embeddings / Learned Recommenders (Go/No-Go Gate)
Only proceed past simple baselines when **all** of the following hold:
1. **Data hygiene complete:** Phase 1 segment/play/session definitions are validated and stable; playback modes (manual vs. shuffle vs. autoplay) are cleanly separated; UTC-offset errors are resolved.
2. **Demonstrated headroom beyond baselines:** On the specific downstream use case (e.g., *non-album, within-library* next-track retrieval or *sparse/less-played track* similarity), recency, time-decayed popularity, Markov/SKNN, and explicit co-occurrence/PMI show a meaningful failure mode (e.g., poor coverage on rare tracks or weak multi-step session generalization) rather than simply matching user repeat habits.
3. **Clear out-of-time gain over convex baselines:** Any embedding model must outperform tuned EASE/SVD/SKNN on **multiple held-out contiguous chronological blocks** (strictly leakage-free; Ji et al., 2023) with paired block-bootstrap uncertainty excluding negligible/noise gains—and without collapsing diversity or regressing on novel/non-album slices.
4. **Defined human-facing purpose:** An actual task requires dense latent vectors (e.g., playlist seeding, drift visualization across years, rare-track neighborhood exploration) where an explicit co-occurrence table or linear baseline is demonstrably insufficient.

---

## 4. Key Limitations of This Export & Plan

- **Single user ($N = 1$):** No generalization to other listeners; statistical power comes from repeated observations over time, not independent individuals.
- **Unobserved context & selection bias:** Location, mood, activity, device-speaker context, and unlogged offline/third-party listening are missing; diurnal associations are not causal effects of clock time.
- **Imperfect artist/genre joins:** Missing or inconsistent genre tags (especially for compilation, classical, multi-artist, or removed catalog tracks) risk MNAR bias across time and playback modes.
- **Unversioned library snapshot:** If the ~8.6k library file reflects only current library state, tracks played and later deleted (or re-tagged) introduce survivorship and historical-label bias.
- **Client-side policy evolution over 9 years:** Changes in Apple Music's app, lossless/spatial updates, shuffle implementation, and autoplay rollout create structural breaks that can masquerade as taste drift.
- **No official public CSV schema:** Apple Music privacy export field semantics must be verified empirically before locking Phase 1 rules.

---

## 5. Primary Public Sources

### Session Segmentation & Music Streaming Logs
- Brost, B., Mehrotra, R., & Jehan, T. (2019). The Music Streaming Sessions Dataset. *Proceedings of The Web Conference (WWW '19)*. https://doi.org/10.1145/3308558.3313641 (arXiv: https://arxiv.org/abs/1901.09851)
- Halfaker, A., Keyes, O., Kluver, D., Thebault-Spieker, J., Nguyen, T., Shores, K., Uduwage, A., & Warncke-Wang, M. (2015). User Session Identification Based on Strong Regularities in Inter-activity Time. *Proceedings of the 24th International Conference on World Wide Web (WWW '15)*. https://doi.org/10.1145/2736277.2741117 (arXiv: https://arxiv.org/abs/1411.2878)
- Jones, R., & Klinkner, K. L. (2008). Beyond the Session Timeout: Automatic Hierarchical Segmentation of Search Topics in Query Logs. *CIKM '08*. https://doi.org/10.1145/1458082.1458176
- Montecchio, N., Roy, P., & Pachet, F. (2020). The skipping behavior of users of music streaming services and its relation to musical structure. *PLOS ONE*. https://doi.org/10.1371/journal.pone.0239418
- Schedl, M., Brandl, S., Lesota, O., Parada-Cabaleiro, E., Penz, D., & Rekabsaz, N. (2022). LFM-2b: A Dataset of Enriched Music Listening Events for Recommender Systems Research and Fairness Analysis. *CHIIR '22*. https://doi.org/10.1145/3498366.3505791

### Diurnal Behavior, Repeat Listening & Algorithmic Confounding
- Anderson, A., Kumar, R., Tomkins, A., & Vassilvitskii, S. (2014). The Dynamics of Repeat Consumption. *Proceedings of the 23rd International Conference on World Wide Web (WWW '14)*. https://doi.org/10.1145/2566486.2568018
- Anderson, A., Maystre, L., Mehrotra, R., Anderson, I., & Lalmas, M. (2020). Algorithmic Effects on the Diversity of Consumption on Spotify. *Proceedings of The Web Conference (WWW '20)*. https://doi.org/10.1145/3366423.3380281
- Chaney, A. J. B., Stewart, B. M., & Engelhardt, B. E. (2018). How Algorithmic Confounding in Recommendation Systems Increases Homogeneity and Decreases Utility. *Proceedings of the 12th ACM Conference on Recommender Systems (RecSys '18)*. https://doi.org/10.1145/3240323.3240370 (arXiv: https://arxiv.org/abs/1710.11214)
- Park, M., Thom, J., Mennicken, S., Cramer, H., & Macy, M. (2019). Global music streaming data reveal diurnal and seasonal patterns of affective preference. *Nature Human Behaviour*, 3, 230–236. https://doi.org/10.1038/s41562-018-0508-z
- Schnabel, T., Swaminathan, A., Singh, A., Chandak, N., & Joachims, T. (2016). Recommendations as Treatments: Debiasing Learning and Evaluation. *ICML 2016 (PMLR 48:1670–1679)*. https://arxiv.org/abs/1602.05352

### Classical Statistical Inference, Dependence, Sparsity & Multiplicity
- Aitchison, J. (1982). The Statistical Analysis of Compositional Data. *Journal of the Royal Statistical Society: Series B*, 44(2), 139–160. https://doi.org/10.1111/j.2517-6161.1982.tb01195.x
- Benjamini, Y., & Hochberg, Y. (1995). Controlling the False Discovery Rate: A Practical and Powerful Approach to Multiple Testing. *Journal of the Royal Statistical Society: Series B*, 57(1), 289–300. https://doi.org/10.1111/j.2517-6161.1995.tb02031.x
- Benjamini, Y., & Yekutieli, D. (2001). The Control of the False Discovery Rate in Multiple Testing Under Dependency. *The Annals of Statistics*. https://doi.org/10.1214/aos/1013699998
- Cameron, A. C., Gelbach, J. B., & Miller, D. L. (2011). Robust Inference With Multiway Clustering. *Journal of Business & Economic Statistics*. https://doi.org/10.1198/jbes.2010.07136
- Cameron, A. C., & Trivedi, P. K. (2013). *Regression Analysis of Count Data* (2nd ed.). Cambridge University Press. https://doi.org/10.1017/CBO9781139013567
- Efron, B. (2010). *Large-Scale Inference: Empirical Bayes Methods for Estimation, Testing, and Prediction*. Cambridge University Press. https://doi.org/10.1017/CBO9780511761362
- Firth, D. (1993). Bias Reduction of Maximum Likelihood Estimates. *Biometrika*, 80(1), 27–38. https://doi.org/10.1093/biomet/80.1.27
- Künsch, H. R. (1989). The Jackknife and the Bootstrap for General Stationary Observations. *The Annals of Statistics*, 17(3), 1217–1241. https://doi.org/10.1214/aos/1176347265
- Liang, K.-Y., & Zeger, S. L. (1986). Longitudinal Data Analysis Using Generalized Linear Models. *Biometrika*, 73(1), 13–22. https://doi.org/10.1093/biomet/73.1.13
- Roberts, D. R., Bahn, V., Ciuti, S., Boyce, M. S., Elith, J., Guillera-Arroita, G., ... Dormann, C. F. (2017). Cross-validation strategies for data with temporal, spatial, hierarchical, or phylogenetic structure. *Ecography*, 40(8), 913–929. https://doi.org/10.1111/ecog.02881
- Wood, S. N. (2017). *Generalized Additive Models: An Introduction with R* (2nd ed.). Chapman and Hall/CRC. https://doi.org/10.1201/9781315370279

### Recommendations, Embeddings, Baselines & Temporal Leakage
- Barkan, O., & Koenigstein, N. (2016). Item2Vec: Neural Item Embedding for Collaborative Filtering. *IEEE MLSP 2016*. https://doi.org/10.1109/MLSP.2016.7738886 (arXiv: https://arxiv.org/abs/1603.04259)
- Campos, P. G., Díez, F., & Cantador, I. (2014). Time-aware recommender systems: a comprehensive survey and analysis of existing evaluation protocols. *User Modeling and User-Adapted Interaction*. https://doi.org/10.1007/s11257-012-9136-x
- Dacrema, M. F., Cremonesi, P., & Jannach, D. (2019). Are We Really Making Much Progress? A Worrying Analysis of Recent Neural Recommendation Approaches. *RecSys '19*. https://doi.org/10.1145/3298689.3347058 (arXiv: https://arxiv.org/abs/1907.06902)
- Hu, Y., Koren, Y., & Volinsky, C. (2008). Collaborative Filtering for Implicit Feedback Datasets. *ICDM 2008*, pp. 263–272. https://doi.org/10.1109/ICDM.2008.22
- Ji, Y., Sun, A., Zhang, J., & Li, C. (2023). A Critical Study on Data Leakage in Recommender System Offline Evaluation. *ACM Transactions on Information Systems (TOIS)*, 41(3), Article 75. https://doi.org/10.1145/3569930 (arXiv: https://arxiv.org/abs/2010.11060)
- Levy, O., & Goldberg, Y. (2014). Neural Word Embedding as Implicit Matrix Factorization. *Advances in Neural Information Processing Systems (NIPS 27)*. https://proceedings.neurips.cc/paper_files/paper/2014/file/feab05aa91085b7a8012516bc3533958-Paper.pdf (companion arXiv: https://arxiv.org/abs/1402.3722)
- Ludewig, M., & Jannach, D. (2018). Evaluation of Session-Based Recommendation Algorithms. *User Modeling and User-Adapted Interaction*. https://doi.org/10.1007/s11257-018-9209-6 (arXiv: https://arxiv.org/abs/1803.09587)
- Ning, X., & Karypis, G. (2011). SLIM: Sparse Linear Methods for Top-N Recommender Systems. *ICDM 2011*. https://doi.org/10.1109/ICDM.2011.134
- Steck, H. (2019). Embarrassingly Shallow Autoencoders for Sparse Data. *Proceedings of The Web Conference (WWW '19)*. https://doi.org/10.1145/3308558.3313710 (arXiv: https://arxiv.org/abs/1905.03375)
