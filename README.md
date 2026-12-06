# Utility Bill Decoder (10Pearls AI App Challenge 001)

Oracle APEX 26.2 (APEXlang), ORDS and Oracle AI Database 26ai. The app reads K-Electric, LESCO and IESCO bill images, extracts the Level 1 JSON, answers the 12 Level 2 questions, and generates `output/level1.csv` and `output/level2.csv`.

**Live app (no login):** http://p1clntirfan.staritcloud.com:81/ords/r/billclg/utility-bill-decoder/home

**Demo video (1:45):** [demo/demo.mp4](demo/demo.mp4), recorded on the live app by `source/scripts/record_demo.py`.

**Full documentation:** [source/README.md](source/README.md). It covers install, running the app, CSV generation, AI usage, design decisions and limitations.

```powershell
Copy-Item source/.env.example .env      # then fill in the connection and the API key
./source/scripts/install.ps1
./source/scripts/generate.ps1 data/test/bills data/test/csv/level1.csv data/test/csv/level2.csv output
```
