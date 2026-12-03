# junk/ — files to review, then delete

Moved here in the Dec 3 reorganization instead of being deleted. Nothing in the repo uses them.
Check the ones that are yours, then delete them (`git rm junk/<file>`) or say if one should be kept.

| File | Whose | Why it's here |
|---|---|---|
| `work-obj93.cf` | Satveer (Oct 22) | GHDL's build index, made again on every build. `.gitignore` now keeps `*.cf` out. |
| `arbiter_wave.ghw` | Satveer (Dec 1) | Old simulation waveform (1.8 MB). New waveforms are made by `run_all_tests.sh` in `proofs/<date>/waves/`. |
| `ram_sim.ghw` | Ben (Nov 12) | Old simulation waveform (8.1 MB), from the 512-bit RAM. |
| `wave.vcd`, `trng_wave.vcd` | Ben (Oct 19) | Old waveforms from the first network and TRNG tests. |
| `flag_table.vhd` | Ben (Nov 22) | Flag table for the first, behavioural Churn Engine. It declares an entity also called `flag_table` (with different ports), so it can't be built together with the Flag Table in `components/flag_table/`. Its job (per-row status for the engine) is now done by `components/flag_table/churn_flag_bridge.vhd`. |
