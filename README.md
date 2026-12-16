# App Timbrature — Moduli 1-5: contenuto completo + ruoli e approvazioni

Questa versione contiene i moduli "di contenuto" dell'app aziendale
descritta nella Specifica Funzionale (v2.0): login aziendale, timbratura
entrata/uscita (con geolocalizzazione puntuale per il calcolo trasferta),
ripartizione delle ore su progetti/task, bollettino di intervento digitale
con firma cliente per i progetti Service, ferie/assenze (malattia,
infortunio) e note spese — più il primo modulo di **ruoli utente e
approvazioni**: chi ha il ruolo di responsabile di cantiere o
responsabile progetti vede una piastrella Approvazioni con le richieste
in sospeso da approvare/respingere. Tutto con coda offline e
sincronizzazione automatica verso Business Central. Nessun middleware
esterno: l'app parla solo con Business Central e con Firebase (per le
notifiche push, non ancora attivate in questa versione).

**Due passaggi di approvazione restano volutamente fuori da questa app**
(vedi discussione con il cliente): l'approvazione lato Salari delle ore
Service e l'approvazione "ufficio" per i bollettini senza firma cliente
sono gestite nativamente in Business Central (Approvals + app ufficiale
Microsoft Business Central), perché i ruoli coinvolti lavorano già
dentro BC tutto il giorno — costruire schermate dedicate nella nostra app
per loro sarebbe stato lavoro ridondante.

**Cosa NON contiene ancora questa versione**: notifiche push, appuntamenti
Service, materiali per Cantieri/Acquedotti, segnalazione ripianificazione
intervento, e l'elenco articoli reale nel bollettino (vedi elenco moduli
in fondo). La doppia scrittura verso SwissSalary avviene interamente lato
Business Central dopo l'approvazione delle ore (vedi specifica, sezione
3.2): l'app non parla mai direttamente con SwissSalary.

---

## 1. Prerequisiti sul tuo computer

- [Flutter SDK](https://docs.flutter.dev/get-started/install) (canale stable)
- Android Studio (gratuito) per compilare/testare su Android
- Un account [GitHub](https://github.com) — già presente ✅
- Un account [Codemagic](https://codemagic.io) (piano gratuito) — da creare quando saremo pronti a compilare per iOS
- **Non serve un Mac**: iOS verrà compilato in cloud tramite Codemagic
- **Nota versioni**: `flutter_appauth` richiede almeno Android 7.0 (API 24)
  come `minSdk` (già confermato funzionante nella build Codemagic) e usa
  un'API leggermente diversa a seconda della versione — questo progetto è
  allineato alla versione 12.x (vedi `pubspec.yaml`).

## 2. Creare il progetto Flutter reale a partire da questi file

Questi file (`lib/`, `pubspec.yaml`) sono il cuore dell'app, ma un progetto
Flutter ha bisogno anche delle cartelle native `android/` e `ios/`, che si
generano automaticamente con un comando (non le ho incluse perché sono
migliaia di file di boilerplate standard, generati identici per tutti):

```bash
# 1. Crea un progetto Flutter vuoto con il nome e l'identificativo giusti
flutter create --org com.nomeazienda -i swift -a kotlin app_timbrature
cd app_timbrature

# 2. Sostituisci i file generati con quelli che ti ho preparato:
#    copia dentro questa cartella il contenuto di lib/, pubspec.yaml,
#    .gitignore e README.md che ti ho consegnato (sovrascrivendo quelli
#    generati automaticamente).

# 3. Installa le dipendenze
flutter pub get

# 4. Verifica che non ci siano errori
flutter analyze
```

> Sostituisci `com.nomeazienda` con l'identificativo reale che vuoi dare
> all'app (es. `com.tuaazienda`) — va scelto una volta sola, prima della
> prima pubblicazione, perché identifica l'app sugli store.

## 3. Configurazione Azure AD (obbligatoria prima di poter fare login)

1. Vai su [portal.azure.com](https://portal.azure.com) → **Azure Active
   Directory** (Microsoft Entra ID) → **Registrazioni app** → **Nuova
   registrazione**.
2. Nome: es. "App Timbrature Mobile".
3. Tipi di account supportati: **Solo account in questa organizzazione**.
4. Piattaforma di reindirizzamento: scegli **Mobile e desktop**, e come URI
   inserisci: `msauth://com.nomeazienda.timbrature/callback` (usa lo stesso
   identificativo scelto al passo 2).
5. **Non generare alcun client secret**: è un'app mobile pubblica, non ne
   serve uno (e non andrebbe mai incorporato nel codice di un'app mobile).
6. In **Autorizzazioni API** → **Aggiungi un'autorizzazione** → cerca
   "Dynamics 365 Business Central" → seleziona `user_impersonation`.
7. Copia **Application (client) ID** e **Directory (tenant) ID** dalla
   pagina "Panoramica" della registrazione.
8. Apri `assets/client_config.json` e sostituisci `azureTenantId` e
   `azureClientId` con i valori copiati, e `redirectUri` con l'URI usato al
   passo 4. **Non serve toccare nessun file .dart**: è tutto in questo
   unico file JSON.
9. **Solo Android**: apri `android/app/build.gradle.kts` (generato al punto
   2) e, dentro `defaultConfig`, aggiungi lo schema del redirect URI
   scelto al passo 4 (la parte prima di `://`, es. `msauth`):
   ```kotlin
   manifestPlaceholders["appAuthRedirectScheme"] = "msauth"
   ```
   Senza questo passaggio, il login su Android compila correttamente (una
   build verde su Codemagic non lo segnala) ma fallisce silenziosamente a
   runtime: il browser non riesce a "tornare" nell'app dopo il login. Su
   iOS non serve alcun passaggio equivalente.

## 4. API attese da Business Central (da sviluppare lato AL)

L'app si aspetta che la tua estensione AL esponga alcune API personalizzate.
Questo è il "contratto" tra app e BC — puoi implementarlo con qualunque
logica interna, purché rispetti input/output descritti qui.

### `GET /assignedProjects` + `GET /assignedJobTasks`

Restituisce **tutti** i progetti/cantieri aperti in BC, uguali per tutti
i dipendenti (nessun filtro per utente, per scelta del cliente: il nome
"assigned" è storico), con i relativi task/attività annidati (usati dal
modulo "Ore su progetti").

```json
{
  "value": [
    {
      "id": "CANT-001",
      "description": "Cantiere Via Stazione 12",
      "tasks": [
        { "id": "T10", "description": "Scavo e fondazioni" },
        { "id": "T20", "description": "Getto solette" }
      ]
    }
  ]
}
```

Il Service non passa dalle commesse: ha le sue API sugli ordini di assistenza
(`serviceAssignments`, `serviceEvents`, `serviceHours`, …).
Le attività non arrivano dentro `assignedProjects`: l'app le legge con una seconda
chiamata `GET /assignedJobTasks` (campi `projectId`, `id`, `description`) e le abbina
per `projectId` nel campo `tasks` del modello. Solo attività di tipo Registrazione. L'attività è
obbligatoria per inviare ore (`POST /timeEntries` senza `taskId` viene rifiutato), quindi
un progetto con `tasks` vuoto non può ricevere ore dall'app.

### `POST /timePunches`

> **Non più usata dall'app dal 14.11.2026**: la timbratura entrata/uscita è
> stata tolta su richiesta del cliente. L'app invia ancora eventuali
> timbrature rimaste in coda da versioni precedenti.

Riceve una singola timbratura da registrare (e da cui, secondo la logica
che deciderai in AL, generare/aggiornare la riga ore del giorno).

Payload inviato dall'app:

```json
{
  "projectId": "CANT-001",
  "punchType": "entrata",
  "timestamp": "2026-09-17T07:02:15.000Z"
}
```

`punchType` può essere: `entrata`, `uscita`, `inizioPausa`, `finePausa`.
Risposta attesa: `200 OK` (o `201 Created`) in caso di successo; qualunque
altro codice viene interpretato dall'app come errore, e la timbratura resta
in coda locale per un nuovo tentativo automatico.

### `POST /timeEntries`

> **Dal 14.11.2026 con orari Dalle-Alle** (commissione paritetica):
> `startTime` / `endTime` ("HH:mm:ss"). BC ricava `hoursWorked` dagli orari,
> arrotondati al centesimo come in app, e divide le ore in mattino e
> pomeriggio alle 12:00, nel registro "Ore mattino/pomeriggio". L'app
> impedisce righe sovrapposte nello stesso giorno.

Riceve una singola riga di ripartizione ore su progetto/task (modulo "Ore
su progetti", vedi specifica funzionale sezione 6). Business Central, una
volta approvata la riga, si occupa internamente di propagarla sia al
modulo Progetti sia a SwissSalary — l'app non parla mai direttamente con
SwissSalary (vedi specifica, sezione 3.2).

**Importante**: `hoursWorked` (ore da caricare sullo stipendio) e
`hoursBillable` (ore da caricare sul progetto/da fatturare al cliente)
sono sempre due campi distinti nel payload, ma per i progetti **Standard**
(Cantieri/Acquedotti) l'app li invia sempre uguali (l'operaio inserisce
un solo valore in quel caso): un dipendente che segna 3 ore lavora 3 ore
tanto sul progetto quanto sullo stipendio. Solo per i progetti **Service**
i due valori possono legittimamente differire, perché le ore fatturate al
cliente e le ore pagate al dipendente sono due decisioni distinte che
l'operaio inserisce separatamente nell'app.

Payload inviato dall'app (esempio Service, con valori differenti):

```json
{
  "projectId": "SERV-045",
  "taskId": "T10",
  "date": "2026-09-17",
  "hoursWorked": 3.5,
  "hoursBillable": 3,
  "note": "Scavo lato nord"
}
```

`taskId` e `note` sono opzionali (possono essere assenti dal payload se
non valorizzati). Stessa logica di risposta e di coda offline di
`/timePunches`.

L'URL completo che l'app compone per queste chiamate è (vedi
`lib/core/config.dart`):

```
https://api.businesscentral.dynamics.com/v2.0/<bcTenantId>/<bcEnvironment>/api/<customApiPublisher>/<customApiGroup>/<customApiVersion>/assignedProjects
https://api.businesscentral.dynamics.com/v2.0/<bcTenantId>/<bcEnvironment>/api/<customApiPublisher>/<customApiGroup>/<customApiVersion>/timePunches
https://api.businesscentral.dynamics.com/v2.0/<bcTenantId>/<bcEnvironment>/api/<customApiPublisher>/<customApiGroup>/<customApiVersion>/timeEntries
```

### `GET /vacationBalances`

Restituisce il saldo ferie/permessi residuo dell'utente, espresso in ore
(vedi specifica funzionale, sezione 8: tutto è gestito in ore, non in
giorni).

```json
{ "balanceHours": 84.5 }
```

### `POST /absenceRequests`

Riceve una richiesta di ferie o una segnalazione di assenza per malattia
o infortunio (vedi specifica funzionale, sezione 8). `hoursPerDay` si
applica a ciascun giorno del periodo `startDate`-`endDate` (che coincidono
per un'assenza di un solo giorno). Nessun flusso di approvazione è
gestito da questa versione dell'app: la richiesta viene raccolta e
inviata così com'è.

Payload inviato dall'app (esempio infortunio, con allegato):

```json
{
  "type": "infortunio",
  "startDate": "2026-09-17",
  "endDate": "2026-09-19",
  "hoursPerDay": 8,
  "incidentDescription": "Caduta da scala durante montaggio ponteggio",
  "incidentLocation": "Cantiere Via Stazione 12",
  "attachmentBase64": "<stringa base64 jpg o pdf>",
  "attachmentFileName": "referto_ps.jpg"
}
```

`type` può essere `ferie`, `malattia` o `infortunio`. `note`,
`incidentDescription`, `incidentLocation` e i campi `attachment*` sono
opzionali per `ferie`; per `malattia` e `infortunio` l'app impone che
l'utente alleghi un documento prima di inviare, quindi `attachmentBase64`
sarà sempre presente in quei due casi.

### `POST /expenseReports`

Riceve una nota spesa, con ricevuta fotografata obbligatoria (vedi
specifica funzionale, sezione 9). Importo sempre in franchi svizzeri
(CHF).

```json
{
  "date": "2026-09-17",
  "category": "carburante",
  "amountChf": 68.40,
  "description": "Rifornimento furgone aziendale",
  "projectId": "CANT-001",
  "taskId": "1010",
  "receiptBase64": "<stringa base64 jpg>",
  "receiptFileName": "scontrino.jpg"
}
```

`category` può essere: `vitto`, `trasporto`, `carburante`, `alloggio`,
`materiali`, `altro`. `description` e `projectId` sono opzionali; se c'è
`projectId` è obbligatorio anche `taskId` (attività della commessa):
SwissSalary non accetta la riga spese con commessa senza attività.

### Bollettino delle ore di progetto (facoltativo): `POST /projectReports` e collegati

**Sulla singola voce ore** (scelta del cliente): in "Ore su progetti" ogni riga
ha il pulsante **Bollettino**, con la spunta verde se è già fatto. Commessa,
attività e Dalle-Alle sono quelli della voce; si aggiungono lavoro svolto,
materiali, foto, nome e firma del cliente. PDF condiviso subito; in coda, in
quest'ordine:

- `POST /projectReports`: `{reportId (Guid generato dall'app), projectId, taskId, date, startTime, endTime, workDescription, clientName}`.
- `POST /projectReportMaterials`: `{reportId, projectId, description, quantity}` (testo libero dal 26.11.2026), solo registrati in BC.
- `POST /projectAttachments`: `{projectId, fileName, fileBase64}`: firma, foto e PDF
  negli allegati della commessa.

Stessa coda locale del Service (`pending_service_actions`, `orderNo` = commessa,
`itemLineNo` = 0). Le azioni non ancora inviate si vedono in fondo a "Ore su
progetti", con l'eventuale errore.

### Service (interventi): `GET /serviceAssignments` e azioni

Sezione Service, su ordini di assistenza standard di BC (vedi
`docs/SERVICE_BC_ANALYSIS.md`). Visibile se `GET /me` restituisce
`modules` con `service` (flag "Tecnico Service" sulla scheda dipendente).

- `GET /serviceAssignments`: interventi assegnati al tecnico dalla Dispatch
  Board (da −7 a +14 giorni). Campi: `id`, `orderNo`, `itemLineNo`,
  `allocationDate`, `allocatedHours`, `state` (`toDo` / `inProgress` /
  `finished` / `reschedule`), `orderDescription`, `itemDescription`,
  `priority`, `zoneCode`, `customerName`, `address`, `postCode`, `city`,
  `contactName`, `phone`, `workDescription`.
- `POST /serviceEvents`: `{orderNo, itemLineNo, eventType: start|finish|reschedule, occurredAt, note, latitude?, longitude?, gpsAccuracy?, gpsStatus?}`
  (GPS opzionale, preso al momento dell'evento).
- `POST /serviceHours`: `{orderNo, itemLineNo, date, workTypeCode, hoursService, hoursSalary, startTime, endTime, note}`.
  `startTime`/`endTime` ("HH:mm:ss"): BC ricava le ore stipendio dagli orari e le divide in mattino/pomeriggio.
  Le ore Service vanno sull'ordine (fattura), le ore stipendio su SwissSalary.
- `POST /serviceMaterials`: `{orderNo, itemLineNo, description, quantity}` (testo libero dal 26.11.2026): riga di tipo Costo sull'ordine con il costo "materiale" della Setup; prezzo dall'ufficio.
- `POST /serviceAttachments`: `{orderNo, fileName, fileBase64}`, allegato all'ordine (firma, foto, PDF).
- `GET /serviceDocuments` (1.0.0.56): documenti dell'ufficio per il montatore, cioè gli allegati (Document Attachment)
  degli ordini assegnati alla risorsa (stessa finestra di `serviceAssignments`), esclusi quelli mandati dall'app.
  Campi `id, resourceNo, orderNo, fileName, fileExtension, attachedAt`; `contentBase64` solo con
  `$filter=id eq N`. Con il server il filtro `resourceNo` lo mette il server, in AND con quello dell'app.
- `GET /workTypes` (`code`, `description`), `GET /materialItems` (`no`, `description`, `unitOfMeasure`).
- `serviceAssignments.startedAt`: inizio effettivo registrato da BC ("Inizia").
- `serviceAssignments.quoteNo` (AL 1.0.0.55): "Nr. offerta" dell'ordine se in BC è attivo "Bollettino su offerta". Pieno = al Termina bollettino senza firma (materiale e manodopera extra, frase `me.serviceQuoteText` con %1 = offerta), PDF solo negli allegati; BC non mette maggiorazione né trasferta.
- Bollettini PDF (AL 1.0.0.55, app 0.20.1): stile comune in `lib/core/report_pdf.dart` (contenuto del bollettino NAV del cliente, aspetto delle sue fatture). `companyBranding` in più: `address`, `postCode`, `city`, `phone`, `email`, `homePage`, `vatNo`, `reportFooter` (Setup "Piè di pagina bollettini (app)"). `serviceAssignments` in più: `billToName`, `billToAddress`, `billToCity` (cliente dell'ordine), `yourReference`.
- `serviceAssignments.state` per appuntamento (AL 1.0.0.55): "reschedule" solo se l'ultimo Termina e riprogramma dall'app è dello stesso giorno dell'appuntamento o dopo; il nuovo appuntamento pianificato dall'ufficio torna "toDo". L'app (0.21.0) esclude i riprogrammati da Prossimo intervento e da fare oggi, nel dettaglio non mostra più Inizia/Termina, e il Termina della home su un intervento chiede Intervento finito / Termina e riprogramma.

Flusso in app: **Inizia** quando si arriva, **Termina** a fine lavoro.
Termina propone le ore, cioè il tempo da Inizia arrotondato al quarto
d'ora, con ore Service e stipendio modificabili. Il pulsante **Ore** serve
per i casi particolari (più giorni, più tipi lavoro). Ore, materiale o
Termina senza Inizia mettono prima in coda l'inizio in automatico.

L'app mette tutto in un'unica coda locale (`pending_service_actions`) e la
invia in ordine di creazione. Se un'azione fallisce, le successive dello
stesso intervento aspettano. I campi solo dell'app hanno il prefisso `_` e
non vengono inviati: BC rifiuta i campi che non conosce.

### `GET /me`

Restituisce l'utente autenticato (identificato dal token Azure AD) e i
suoi ruoli. Determina cosa mostra l'app (es. la piastrella Approvazioni):
i ruoli non sono mai calcolati o memorizzati lato app, solo letti da BC
ad ogni avvio.

```json
{
  "value": [
    {
      "employeeId": "E-045",
      "fullName": "Marco Rossi",
      "roles": ["dipendente", "responsabileCantiere"]
    }
  ]
}
```

`roles` è un array che può contenere: `dipendente` (sempre presente),
`responsabileCantiere` (approva lo straordinario sulle commesse di cui è
Capo Cantiere, o come Approvatore Predefinito).

Dalla 0.18.0 anche `clockMode` (bool, Setup "Timbratura Inizia/Termina") e
`clockRules` ("12:30|17:30|1" = chiusura automatica mattino | chiusura
automatica pomeriggio | ore minime di pausa). L'app li tiene sul telefono
(valgono offline).

Dalla 0.19.0 anche `canClockForOthers` (bool): vero solo con "Squadre" attivo
nella Setup (e la timbratura Inizia/Termina) per un caposquadra. L'app lo tiene
sul telefono, come `clockMode`.

### `POST /clockPunches` (timbratura Inizia/Termina, 0.18.0)

Con `me.clockMode` le ore non si scrivono più Dalle-Alle: Inizia/Termina dalla
home (mattino, pomeriggio, pausa) e Inizia dal dettaglio intervento. Coda
locale (`pending_clock_events`), inviata per prima da `SyncService`, in ordine.

```json
{
  "punchId": "uuid dell'Inizia (lo stesso al Termina)",
  "punchAction": "start | end",
  "source": "progetti | service | pausa",
  "dayPart": "mattino | pomeriggio | none (pausa)",
  "projectId": "C-1001", "taskId": "100",
  "orderNo": "SO-0042", "itemLineNo": 10000,
  "date": "2026-12-07", "punchTime": "07:02:13",
  "occurredAt": "2026-12-07T06:02:13.000Z",
  "hoursService": 2.5,
  "latitude": 46.0, "longitude": 8.9, "gpsAccuracy": 12, "gpsStatus": "ok",
  "autoClosed": true
}
```

`projectId`/`taskId` solo per progetti, `orderNo`/`itemLineNo` solo per
service. `hoursService` solo sul Termina di un segmento Service (ore da
fatturare indicate nella chiusura dell'intervento; assente = durata).
`autoClosed` solo sul Termina generato dall'app per una timbratura rimasta
aperta oltre il limite (allora `punchTime` = l'ora limite). In clock mode la
chiusura intervento non invia più `serviceHours`.

**Squadra (0.19.0, AL 1.0.0.52).** Il caposquadra timbra anche per i membri
della squadra: per ogni persona un Inizia/Termina con il **suo** `punchId`,
più questi campi:

```json
{
  "memberNo": "E0042",
  "externalResourceNo": "R-EXT-01",
  "teamId": "guid comune alle timbrature della squadra iniziate insieme"
}
```

`memberNo` = numero dipendente SwissSalary del collega; `externalResourceNo`
= risorsa BC di un esterno (uno dei due, mai insieme). La timbratura del
caposquadra non ha `memberNo` (ma ha `teamId` se c'è una squadra). Il Termina
di un membro ripete il `memberNo`/`externalResourceNo` del suo Inizia e non ha
mai `hoursService` (BC usa le ore timbrate). Gli esterni non timbrano la pausa
(BC la rifiuta): all'Inizia pausa il loro lavoro si chiude. Il collega che
termina dal suo telefono una timbratura aperta dal caposquadra manda il
Termina senza `memberNo` (a suo nome).

### `GET /clockPunches` (0.19.0)

Le timbrature del chiamante (filtro sul dipendente di BC o del server di
login; l'app chiede `$filter=date ge <ieri>`, che il server sostituisce con
il suo). Campi: `punchId`, `employeeNo`, `teamLeaderNo`, `externalResourceNo`,
`teamId`, `source`, `dayPart`, `projectId`, `taskId`, `orderNo`, `itemLineNo`,
`date`, `startTime`, `endTime`, `status` (`open | closed | autoClosed`).
L'app del collega, all'apertura della home, al ritorno nell'app e a ogni
sincronizzazione, salva le timbrature `open` con `teamLeaderNo` pieno che non
ha ancora: le mostra ("Timbratura aperta dal caposquadra …") con il solo
Termina e blocca un nuovo Inizia finché sono aperte. Se in BC risultano
chiuse (dal caposquadra o in automatico) le chiude anche sul telefono.

### `GET /teamMembers` (0.19.0)

Chi il caposquadra può mettere in squadra (vuoto con "Squadre" spento):

```json
{ "value": [
  { "memberNo": "E0042", "external": false, "name": "Luca Bianchi", "resourceNo": "LB" },
  { "memberNo": "R-EXT-01", "external": true, "name": "Ditta Rossi", "resourceNo": "R-EXT-01" }
] }
```

Interni: `memberNo` = numero dipendente (l'app toglie il proprio, da
`me.employeeId`); esterni: `memberNo` = numero risorsa. Copia locale per
l'offline (`team_members.json`); la squadra scelta vale per la giornata
(`team_today.json`) e la riprende l'Inizia successivo.

### `GET /pendingApprovals`

Restituisce le richieste in attesa dell'approvazione dell'utente
corrente: solo quelle delle commesse di cui è Capo Cantiere o di cui è
Approvatore Predefinito del dipendente. Vedi
`docs/PROJECT_REFERENCE.md`, sezione 3.4. Letta sempre live (nessuna coda offline
in lettura: una lista di approvazioni non aggiornata sarebbe più dannosa
che utile).

```json
{
  "value": [
    {
      "id": "APR-00123",
      "type": "oreCantiereStraordinario",
      "employeeName": "Luca Bianchi",
      "projectDescription": "Cantiere Via Stazione 12",
      "date": "2026-09-17",
      "hours": 9.5,
      "note": null
    }
  ]
}
```

`type` è `oreCantiereStraordinario` (ore che superano l'orario
contrattuale giornaliero) oppure `chiusuraAutomatica` (timbratura da
verificare). Dalla 0.18.0 anche `startTime`, `endTime` e `verifyReason`
(testo, pieno quando la riga va verificata: chiusa automaticamente o fuori
dalle regole della giornata); l'app lo mostra in arancione. Business Central approva automaticamente quelle
entro l'orario contrattuale e instrada qui solo le eccedenze.

### `POST /pendingApprovals/{id}/decision`

Riceve la decisione di un responsabile su una richiesta in sospeso.

```json
{
  "decision": "approved",
  "note": "Confermato con il caposquadra"
}
```

`decision` può essere `approved` o `rejected`. `note` è opzionale.

L'URL completo che l'app compone per queste chiamate è (vedi
`lib/core/config.dart`):

```
https://api.businesscentral.dynamics.com/v2.0/<bcTenantId>/<bcEnvironment>/api/<customApiPublisher>/<customApiGroup>/<customApiVersion>/assignedProjects
https://api.businesscentral.dynamics.com/v2.0/<bcTenantId>/<bcEnvironment>/api/<customApiPublisher>/<customApiGroup>/<customApiVersion>/timePunches
https://api.businesscentral.dynamics.com/v2.0/<bcTenantId>/<bcEnvironment>/api/<customApiPublisher>/<customApiGroup>/<customApiVersion>/timeEntries
https://api.businesscentral.dynamics.com/v2.0/<bcTenantId>/<bcEnvironment>/api/<customApiPublisher>/<customApiGroup>/<customApiVersion>/vacationBalances
https://api.businesscentral.dynamics.com/v2.0/<bcTenantId>/<bcEnvironment>/api/<customApiPublisher>/<customApiGroup>/<customApiVersion>/absenceRequests
https://api.businesscentral.dynamics.com/v2.0/<bcTenantId>/<bcEnvironment>/api/<customApiPublisher>/<customApiGroup>/<customApiVersion>/expenseReports
https://api.businesscentral.dynamics.com/v2.0/<bcTenantId>/<bcEnvironment>/api/<customApiPublisher>/<customApiGroup>/<customApiVersion>/me
https://api.businesscentral.dynamics.com/v2.0/<bcTenantId>/<bcEnvironment>/api/<customApiPublisher>/<customApiGroup>/<customApiVersion>/pendingApprovals
```

Aggiorna in `assets/client_config.json` i valori `bcEnvironment`,
`customApiPublisher`, `customApiGroup`, `customApiVersion` in modo che

coincidano con quelli scelti nella tua estensione AL (anche qui, nessun
file .dart da modificare).

### Geolocalizzazione al momento della timbratura (calcolo trasferta)

> **14.11.2026**: tolta dalla timbratura (che non c'è più) e spostata sul
> salvataggio delle righe ore (`timeEntries`, campi `latitude`/`longitude`)
> e sugli eventi degli interventi (`serviceEvents`). La descrizione sotto,
> sul calcolo della trasferta dal punto di timbratura, è solo storica.
>
> **07.12.2026, GPS obbligatorio** (Setup BC "GPS obbligatorio per timbrare" → `me.gpsRequired`,
> AL 1.0.0.49, app 0.17.0): senza posizione precisa consentita e GPS acceso non si timbra
> (`lib/core/gps_guard.dart`, schermata Permessi all'avvio e avviso in home; fotocamera
> consentita, foto mai obbligatorie). Il punto si aspetta fino a 20 s; oltre, la timbratura
> passa con `gpsStatus = noFix`. In più su `timeEntries`, `serviceEvents`, `timePunches`:
> `gpsAccuracy` (metri) e `gpsStatus` (ok / noFix / mocked = posizione simulata su Android).
> Con l'opzione spenta resta il comportamento sotto (facoltativo, 6 s).

Ogni timbratura include ora, quando disponibile, un singolo punto GPS
(campi `latitude`/`longitude` già presenti nel payload di `/timePunches`
fin dal primo modulo). **Non è un tracciamento continuo**: si cattura un
solo punto al momento del tocco, con permesso di localizzazione "quando
in uso" (non "sempre"/background) — nessun impatto rilevante sulla
batteria, nessuna delle complicazioni di revisione store che il
tracciamento continuo comporterebbe.

Se il permesso è negato, il GPS è spento, o la richiesta va in timeout
(6 secondi), la timbratura viene comunque registrata senza coordinate:
non è mai bloccante (vedi `lib/services/location_service.dart`).

**Calcolo della zona di trasferta: responsabilità di Business Central,
non dell'app.** L'app si limita a fornire le coordinate del punto di
timbratura; è la tua estensione AL a:
1. conoscere le coordinate fisse della sede centrale (da configurare in
   BC, non nell'app, così restano modificabili senza ricompilare nulla),
2. calcolare la distanza in linea d'aria tra sede e punto di timbratura,
3. mappare la distanza sulla fascia/zona di trasferta corretta secondo le
   regole del CCL applicabile (fasce ancora da ricevere dal cliente al
   momento della stesura di questo modulo),
4. generare la relativa voce di indennità in SwissSalary.

Questo mantiene coerente l'architettura del progetto (sezione 3.2):
nessuna logica di business nell'app, Business Central resta l'unico
"motore" applicativo.

**Permesso nativo richiesto:**
- **iOS**: aggiungi in `ios/Runner/Info.plist` (oltre alle chiavi già
  presenti per fotocamera/galleria):
  ```xml
  <key>NSLocationWhenInUseUsageDescription</key>
  <string>Serve per calcolare l'indennità di trasferta in base alla distanza dalla sede.</string>
  ```
- **Android**: il pacchetto `geolocator` aggiunge automaticamente il
  permesso `ACCESS_FINE_LOCATION` al manifest; in Google Play Console
  andrà comunque compilata la sezione "Sicurezza dei dati" dichiarando
  l'uso della posizione (motivo: calcolo trasferta, non pubblicità né
  tracciamento).

### Permessi nativi richiesti (fotocamera e galleria)

I moduli Bollettino, Ferie/Assenze e Note spese usano la fotocamera e la
galleria del dispositivo (pacchetto `image_picker`) per allegare foto,
certificati e ricevute. Su **iOS** è obbligatorio aggiungere due stringhe
descrittive in `ios/Runner/Info.plist` (generato al punto 2), altrimenti
l'app va in crash non appena l'utente tenta di scattare una foto o aprire
la galleria:

```xml
<key>NSCameraUsageDescription</key>
<string>Serve per allegare foto ai bollettini, certificati e ricevute.</string>
<key>NSPhotoLibraryUsageDescription</key>
<string>Serve per allegare foto esistenti ai bollettini, certificati e ricevute.</string>
```

Su **Android**, `image_picker` gestisce automaticamente i permessi
necessari: normalmente non serve alcuna modifica manuale.

## 5. Provare l'app in locale

```bash
flutter run
```

Va lanciato con un emulatore Android avviato (o un telefono collegato via
USB con debug abilitato). Finché i valori in `config.dart` sono ancora
placeholder, il login e le chiamate API non funzioneranno: è normale, va
completata prima la configurazione dei punti 3 e 4.

## 6. Caricare il progetto su GitHub

```bash
git init
git add .
git commit -m "Primo modulo: login e timbratura"
git branch -M main
git remote add origin https://github.com/<tuo-utente>/<nome-repo>.git
git push -u origin main
```

(Crea prima la repository vuota su github.com, senza README, per evitare
conflitti con `git push`.)

## 7. Compilare e pubblicare (quando saremo a quel punto)

Con Codemagic collegato alla repository GitHub, la pipeline gratuita può
compilare sia Android che iOS e inviarli in automatico. Preparo la
configurazione (`codemagic.yaml`) quando arriviamo alla fase di rilascio
— non è necessaria per proseguire lo sviluppo dei prossimi moduli.

**Importante — distribuzione privata, non App Store pubblico (iOS):**
questa è un'app aziendale ad uso interno di una singola azienda cliente
per volta, non un'app rivolta al pubblico generico. Le linee guida Apple
(punto 3.2.2) riservano l'App Store pubblico ad app per "una vasta gamma
di clienti esterni", e il punto 4.3 (Spam) vieta esplicitamente di
pubblicare più app quasi identiche (stesso codice, solo branding diverso)
dallo stesso account sviluppatore — è uno scenario che capita spesso ai
fornitori di soluzioni white-label e che porta al rifiuto delle app
successive alla prima.

Il canale corretto per questo caso è **Apple Business Manager – Custom
Apps** (distribuzione privata): stessa infrastruttura dell'App Store
(aggiornamenti automatici inclusi), ma l'app è visibile e installabile
solo dall'organizzazione del cliente specifico a cui viene assegnata, non
è cercabile pubblicamente. Nessun impatto sul codice: cambia solo
l'impostazione "Privata" anziché "Pubblica" in App Store Connect, più la
registrazione (gratuita) della vostra azienda su Apple Business Manager.
Per Android esiste l'equivalente (Managed Google Play, distribuzione
privata per organizzazione), anche se Google è storicamente più
permissivo su questo aspetto specifico.

## 8. Onboarding di un nuovo cliente (uso come prodotto rivendibile)

L'app è pensata fin dall'inizio per essere ricompilata per clienti diversi
senza toccare il codice. Per una nuova build cliente, la procedura è
sempre la stessa checklist:

1. **`assets/client_config.json`** — sostituire con i valori del nuovo
   cliente (nome azienda, colore del brand in esadecimale, tenant/client ID
   Azure AD del cliente, ambiente e nomi API di Business Central del
   cliente). Vedi sezioni 3 e 4 sopra per come ottenere questi valori.
2. **`assets/branding/icon.png`** — icona del cliente (1024x1024 px), poi
   lanciare `flutter pub run flutter_launcher_icons` per generare
   automaticamente tutte le icone native Android/iOS.
3. **`assets/branding/logo.png`** — logo mostrato nella schermata di login
   (opzionale in questa prima versione, che usa un'icona segnaposto).
4. **Nome pacchetto/bundle ID** — se il cliente richiede un proprio
   identificativo univoco (anziché una variante di
   `com.nomeazienda.timbrature`), va rigenerato il progetto nativo con
   `flutter create --org com.clientexyz ...` come al punto 2 di questa guida.
5. **Distribuzione** — ogni cliente ottiene una propria app assegnata alla
   propria organizzazione tramite Apple Business Manager (distribuzione
   privata, vedi sezione 7) e/o Managed Google Play, pubblicata dal vostro
   account sviluppatore: l'abbonamento annuale Apple (99 USD/anno) e quello
   una tantum Google (25 USD) coprono un numero illimitato di app, quindi
   rivendere a più clienti non moltiplica questi costi.

Nessun passaggio di questa checklist richiede di scrivere o modificare
codice Dart: è pensata per essere eseguita anche da chi segue solo la
parte Business Central/commerciale del progetto.

## 9. Prossimi moduli

Nell'ordine suggerito dalla roadmap della specifica funzionale:

1. ✅ Login + Timbratura (con cattura GPS puntuale per il calcolo
   trasferta lato BC — fasce di distanza ancora da ricevere dal cliente)
2. ✅ Ore su progetti/task (ripartizione ore con distinzione ore
   stipendio/ore fattura per i progetti Service, controllo di coerenza con le
   timbrature; la doppia scrittura verso SwissSalary avviene lato BC dopo
   l'approvazione, non è compito dell'app)
3. ✅ Bollettino di intervento digitale (progetti Service, firma cliente,
   foto, generazione PDF condiviso immediatamente sul posto)
4. ✅ Ferie, Assenze (malattia/infortunio, gestite in ore) e Note spese
   (in CHF, con ricevuta fotografata)
5. ✅ Ruoli utente e Approvazioni (straordinario Cantieri/Acquedotti e
   lato Progetti delle ore Service; il lato Salari e l'approvazione
   "ufficio" restano nativi in Business Central)
6. Appuntamenti Service (letti da BC, mostrati al tecnico)
7. Materiali per Cantieri/Acquedotti (senza firma/fattura, a differenza
   del bollettino Service)
8. Segnalazione ripianificazione intervento non concluso (nota + allegato,
   la ripianificazione vera e propria avviene in BC)
9. Bollettino: materiali da vero elenco articoli BC (non testo libero),
   allegato generico, e generazione automatica della fattura
10. Notifiche push (Firebase)

### Mattino / pausa pranzo / pomeriggio (26.11.2026)

- `POST /timeEntries` e `POST /serviceHours`: campo `dayPart` = `mattino` | `pomeriggio`.
- `POST /lunchBreaks`: `{date, startTime, endTime}` (più `employeeId` dal server di login). Una per giorno:
  la nuova sostituisce la precedente.
- `GET /me`: `dayRules` = "fine mattino|ore max mattino|pausa dalle|pausa entro|pausa min|pomeriggio
  dalle|fine pomeriggio|ore max pomeriggio" (es. "12:30|5.5|12:00|14:00|1|13:00|23:59|5.5").
- Controlli bloccanti uguali in app (`lib/core/day_parts.dart`) e in BC (`SS Work Time Mgt`).

### Bollettino a regia (26.11.2026)

- Mattonella "Bollettino a regia" nella home (`ProjectReportsScreen`): elenco dei bollettini fatti dal
  telefono e "Nuovo bollettino" (progetto, WBS, giorno, descrizione intervento, materiale, manodopera,
  foto, firma).
- `POST /projectReports` `{reportId, projectId, taskId, date, workDescription, clientName}`;
  `POST /projectReportMaterials` `{reportId, projectId, description, quantity}`;
  `POST /projectReportLabor` `{reportId, projectId, workerName, hours}`;
  `POST /projectAttachments` `{reportId, projectId, fileName, fileBase64}` (firma, foto, PDF per ultimo: BC
  lo salva sul bollettino e lo manda per email al Capo Cantiere).

### Ferie con approvazione (26.11.2026)

- `POST /absenceRequests`: in più `approverResourceNo` (ferie) e `appRequestId` (id locale).
- `GET /vacationApprovers`: `{id, name}` dei responsabili. `GET /absenceStatuses`: `{appRequestId, approvalStatus
  (none|pendingFirst|pendingSecond|approved|rejected), decisionComment}`.
- `GET /vacationApprovals`, `PATCH /vacationDecisions({id})` `{decision, comment}` (If-Match: *), solo login Microsoft.
- `GET /me`: `apprentice`, `firstVacationDate`; ruolo `approvatoreFerie`.

