| scenario | ok | link | fps | freezes | worst ms | video ms p50/p95 | touch p95 | audio % | rebuilds | notes |
|---|---|---|---|---|---|---|---|---|---|---|
| ideal | PASS | up | 31 | 0 | 72 | 8/43 | 3 | 100 | 0 |  |
| normal | PASS | up | 31 | 0 | 74 | 16/42 | 4 | 99 | 0 |  |
| weak | PASS | up | 31 | 0 | 271 | 31/233 | 11 | 99 | 0 |  |
| very_weak | FAIL | up | 26 | 5 | 1432 | 39/2206 | 3 | 98 | 1 |  |
| high_delay | PASS | up | 26 | 0 | 321 | 68/101 | 66 | 99 | 1 |  |
| jitter | PASS | up | 27 | 0 | 316 | 68/106 | 81 | 99 | 1 |  |
| dip | FAIL | up | 27 | 4 | 1793 | 28/2811 | 3 | 97 | 1 |  |
| outage_3s | PASS | up | 25 | 1 | 3175 | 11/2373 | 4 | 90 | 1 |  |
| decoder_hiccup | PASS | up | 29 | 1 | 1160 | 9/43 | 3 | 99 | 0 |  |
| rotation | PASS | up | 31 | 0 | 304 | 12/43 | 3 | 99 | 0 |  |
| udp_2pct_loss | PASS | up | 25 | 0 | 458 | 1/3 | 3 | 100 | 1 |  |
| qr_scan | PASS | up | 32 | 0 | 73 | 9/42 | 3 | 99 | 0 | QR 5/6 noise |
| game_keys | PASS | up | 32 | 0 | 72 | 8/41 | 4 | 100 | 0 | fingers 2 stuck 0 |
| game_aim | PASS | up | 32 | 0 | 67 | 7/19 | 4 | 100 | 0 | fingers 3 stuck 0 |
| file_fast | PASS | up | 32 | 0 | 284 | 11/41 | 11 | 99 | 1 | f_done 4.69 MB/s |
| file_wifi_weak | PASS | up | 27 | 0 | 325 | 31/114 | 4 | 100 | 1 | f_done 1.09 MB/s |
| soak | PASS | up | 28 | 7 | 3179 | 10/105 | 4 | 98 | 4 | f_done 1.81 MB/s fingers 3 stuck 0, memory 19->22 MB |
