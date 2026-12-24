# 3D Scanner

Aplicație nativă pentru iPhone Pro (LiDAR, de la 12 Pro încoace, iOS 17+) care scanează clădiri, machete, oameni, încăperi și obiecte și le transformă în modele 3D. Scanează cu senzorul de adâncime, nu din fotografii: LiDAR pe spate, TrueDepth pentru fețe. Totul se calculează pe telefon.

## Instalare pe iPhone

**Prin TestFlight:** workflow-ul `testflight` semnează și urcă aplicația de fiecare dată când se schimbă `TestFlight/WhatToTest.ro.txt`. Are nevoie de patru secrete în repo: `APPLE_TEAM_ID`, `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (cheie App Store Connect cu rol Admin).

**Cu un Mac:** deschide `Scanner3D.xcodeproj` în Xcode 16 sau mai nou, alege contul tău Apple la *Signing & Capabilities → Team*, conectează telefonul și apasă Run. Pe telefon pornește *Setări → Intimitate și securitate → Mod dezvoltator*. Cu un cont gratuit aplicația merge 7 zile, apoi o instalezi din nou.

**Fără Mac:** fiecare versiune este compilată automat pe GitHub. Din *Actions → build → Artifacts* descarci `Scanner3D-unsigned` și îl instalezi cu un program de tip Sideloadly sau AltStore, cu contul tău Apple.

## Cum e făcută

- `ScanCore/`: geometria, fără nimic legat de iPhone, testabilă oriunde cu `swift test`.
  - `Volume` unește cadrele de adâncime într-un câmp de distanțe (TSDF), `Tracker` corectează deriva poziției, `Surface` scoate plasa.
  - `Repair`, `Finish`, `Simplify`: găuri, tăieturi, talpă plată, mai puține triunghiuri.
  - `Export`: STL, 3MF, OBJ, PLY, GLB, DXF.
- `Scanner3D/`: aplicația (SwiftUI, ARKit, SceneKit).
- `Tools/screens.sh`: capturi cu fiecare ecran, în simulator, cu modelele din `Scanner3D/Models/`.
