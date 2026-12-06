# Utility Bill Decoder (10Pearls AI App Challenge 001)

An Oracle APEX 26.2 app on ORDS and Oracle AI Database 26ai. It reads K-Electric, LESCO and IESCO bill images, extracts the Level 1 JSON, answers the 12 Level 2 questions, and generates `level1.csv` and `level2.csv` for a folder of bills.

- **Reviewer map:** [REVIEW.md](REVIEW.md) maps each Participant Guide requirement to the file or page that meets it, and says how to check it.
- **Live app (no login):** http://p1clntirfan.staritcloud.com:81/ords/r/billclg/utility-bill-decoder/home
- **Demo:** [demo/demo.mp4](demo/demo.mp4)
- **Results:** [output/level1.csv](output/level1.csv) and [output/level2.csv](output/level2.csv)
- **Documentation:** [source/README.md](source/README.md) covers runtime, install (App Builder + SQL Workshop), using the app, AI usage, the LLM trajectory, design decisions and limitations.
