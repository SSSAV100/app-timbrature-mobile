import { app, HttpRequest, HttpResponseInit, InvocationContext } from '@azure/functions';
import { getCustomer } from '../lib/config';
import { bcFetch, bcFetchAllPages, odataString } from '../lib/bc';
import { verifyToken } from '../lib/token';

// /api/bc/{entitySet...}: le chiamate dell'app (login utente e password)
// inoltrate al BC del cliente, a nome del dipendente del pass.
// - lettura: il server filtra per il dipendente dove serve (BC non ha l'utente);
// - inserimento: il server mette employeeId nel corpo (BC lo accetta solo dal server);
// - approvazioni (1.0.0.57): in lettura il server indica a BC chi guarda (viewerEmployeeNo),
//   nelle decisioni (PATCH) chi decide (employeeId); BC le mostra e le accetta solo se il
//   dipendente è approvatore ("Utente BC" sulla scheda). appLogins non è disponibile da qui.

// Insiemi di entità permessi e filtro per dipendente da imporre in lettura.
// Campo FlowFilter "SS Viewer Employee No." delle pagine delle approvazioni (nome OData
// verificato su BC il 18.12.2026: senza suffisso _FilterOnly).
const VIEWER_FILTER = 'viewerEmployeeNo';

// Decisioni sulle approvazioni: PATCH su un solo record, chiave numerica.
const DECISION_PATH = /^(approvalDecisions|vacationDecisions)\(\d+\)$/;

const READ_FILTER: Record<string, ((emp: string, res: string) => string) | null> = {
  me: (emp) => `employeeId eq ${odataString(emp)}`,
  vacationBalances: (emp) => `employeeNo eq ${odataString(emp)}`,
  serviceAssignments: (_emp, res) => `resourceNo eq ${odataString(res || '-')}`,
  assignedProjects: null,
  assignedJobTasks: null,
  workTypes: null,
  materialItems: null,
  companyBranding: null,
  pendingApprovals: (emp) => `${VIEWER_FILTER} eq ${odataString(emp)}`,
  vacationApprovers: null,
  vacationApprovals: (emp) => `${VIEWER_FILTER} eq ${odataString(emp)}`,
  absenceStatuses: (emp) => `employeeNo eq ${odataString(emp)}`,
  clockPunches: (emp) => `employeeNo eq ${odataString(emp)}`,
  teamMembers: null,
  // Documenti per il montatore (16.12.2026): allegati dell'ufficio sugli ordini assegnati.
  serviceDocuments: (_emp, res) => `resourceNo eq ${odataString(res || '-')}`,
  // Note del pianificatore sul tecnico (23.12.2026, BC 1.0.0.62): solo quelle della sua risorsa.
  resourceNotes: (_emp, res) => `resourceNo eq ${odataString(res || '-')}`,
};

// Insiemi in cui il filtro dell'app (es. id eq 12 per scaricare un file) resta, in AND con
// quello del dipendente: così può solo restringere, mai allargare.
const KEEP_APP_FILTER = new Set(['serviceDocuments']);

const WRITE_SETS = new Set([
  'timeEntries',
  'timePunches',
  'absenceRequests',
  'expenseReports',
  'serviceEvents',
  'serviceHours',
  'serviceMaterials',
  'serviceAttachments',
  'projectReports',
  'projectReportMaterials',
  'projectAttachments',
  'lunchBreaks',
  'projectReportLabor',
  'clockPunches',
]);

export async function bcProxy(request: HttpRequest, context: InvocationContext): Promise<HttpResponseInit> {
  const claims = verifyToken(request.headers.get('authorization'));
  if (!claims) return { status: 401, jsonBody: { error: 'Sessione scaduta, rifare il login.' } };
  const customer = getCustomer(claims.cust);
  if (!customer) return { status: 401, jsonBody: { error: 'Azienda non più configurata.' } };

  const path = request.params.path ?? '';
  const entitySet = path.split(/[(/?]/)[0];
  const method = request.method.toUpperCase();

  try {
    let response: Response;
    if (method === 'GET') {
      if (!(entitySet in READ_FILTER)) return { status: 404, jsonBody: { error: 'Risorsa non disponibile.' } };
      const query = new URLSearchParams(request.query);
      const filter = READ_FILTER[entitySet];
      if (filter) {
        const forced = filter(claims.sub, claims.res);
        const own = query.get('$filter');
        query.set('$filter', own && KEEP_APP_FILTER.has(entitySet) ? `(${own}) and ${forced}` : forced);
      }
      const qs = query.toString().replace(/%24/g, '$');
      response = await bcFetch(customer, qs ? `${path}?${qs}` : path, { method });
    } else if (method === 'POST' && WRITE_SETS.has(entitySet) && path === entitySet) {
      const body = (await request.json()) as Record<string, unknown>;
      body.employeeId = claims.sub;
      response = await bcFetch(customer, path, { method, body: JSON.stringify(body) });
    } else if (method === 'PATCH' && DECISION_PATH.test(path)) {
      const body = (await request.json()) as Record<string, unknown>;
      body.employeeId = claims.sub;
      response = await bcFetch(customer, path, {
        method,
        body: JSON.stringify(body),
        ifMatch: request.headers.get('if-match') ?? '*',
      });
    } else {
      return { status: 403, jsonBody: { error: 'Operazione non disponibile con il login utente e password.' } };
    }

    // Letture di elenchi: tutte le pagine di BC in una sola risposta (22.12.2026).
    const text =
      method === 'GET' && response.ok && path === entitySet
        ? await bcFetchAllPages(customer, response)
        : await response.text();
    if (!response.ok) context.warn(`${method} ${entitySet} -> ${response.status}: ${text.slice(0, 500)}`);
    return {
      status: response.status,
      headers: { 'Content-Type': response.headers.get('content-type') ?? 'application/json' },
      body: text,
    };
  } catch (e) {
    context.error(e);
    return { status: 502, jsonBody: { error: 'Business Central non raggiungibile, riprovare più tardi.' } };
  }
}

app.http('bc', {
  methods: ['GET', 'POST', 'PATCH', 'DELETE'],
  authLevel: 'anonymous',
  route: 'bc/{*path}',
  handler: bcProxy,
});
