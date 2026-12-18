import { TableClient } from '@azure/data-tables';

// Blocco dopo troppi tentativi di login sbagliati (18.12.2026): 5 errori entro 15 minuti sullo stesso
// codice azienda + nome utente bloccano quel nome utente per 15 minuti. Il conteggio sta nella
// tabella "loginattempts" dell'archivio della Function (AzureWebJobsStorage). Se la tabella non
// risponde il login non si blocca (si registra l'errore): meglio un login senza blocco che nessun login.

export const MAX_FAILURES = 5;
export const WINDOW_MINUTES = 15;
export const LOCK_MINUTES = 15;

interface Attempts {
  partitionKey: string;
  rowKey: string;
  failures: number;
  firstFailure: string;
  lockedUntil?: string;
}

let client: TableClient | undefined;
let ready: Promise<void> | undefined;

function table(): TableClient {
  if (!client) {
    client = TableClient.fromConnectionString(process.env.AzureWebJobsStorage ?? '', 'loginattempts');
    ready = client.createTable().catch(() => undefined);
  }
  return client;
}

// Chiavi della tabella: niente / \ # ? e caratteri di controllo, quindi esadecimale.
const keys = (company: string, username: string) => ({
  partitionKey: Buffer.from(company.trim().toUpperCase()).toString('hex'),
  rowKey: Buffer.from(username.trim().toUpperCase()).toString('hex'),
});

async function read(company: string, username: string): Promise<Attempts | undefined> {
  const t = table();
  await ready;
  const { partitionKey, rowKey } = keys(company, username);
  try {
    return await t.getEntity<Attempts>(partitionKey, rowKey);
  } catch (e) {
    if ((e as { statusCode?: number }).statusCode === 404) return undefined;
    throw e;
  }
}

/** Minuti di blocco rimasti (0 = non bloccato). */
export async function lockedMinutes(company: string, username: string, now = new Date()): Promise<number> {
  const row = await read(company, username);
  if (!row?.lockedUntil) return 0;
  const ms = new Date(row.lockedUntil).getTime() - now.getTime();
  return ms > 0 ? Math.ceil(ms / 60000) : 0;
}

/** Registra un tentativo sbagliato. True se da adesso il nome utente è bloccato. */
export async function recordFailure(company: string, username: string, now = new Date()): Promise<boolean> {
  const row = await read(company, username);
  const windowStart = now.getTime() - WINDOW_MINUTES * 60000;
  const stillLocked = row?.lockedUntil && new Date(row.lockedUntil).getTime() > now.getTime();
  const inWindow = row && !stillLocked && new Date(row.firstFailure).getTime() >= windowStart && !row.lockedUntil;
  const failures = inWindow ? row.failures + 1 : 1;
  const entity: Attempts = {
    ...keys(company, username),
    failures,
    firstFailure: inWindow ? row.firstFailure : now.toISOString(),
  };
  const locked = failures >= MAX_FAILURES;
  if (locked) entity.lockedUntil = new Date(now.getTime() + LOCK_MINUTES * 60000).toISOString();
  await table().upsertEntity(entity, 'Replace');
  return locked;
}

/** Login riuscito: azzera il conteggio. */
export async function clearFailures(company: string, username: string): Promise<void> {
  const { partitionKey, rowKey } = keys(company, username);
  await table()
    .deleteEntity(partitionKey, rowKey)
    .catch(() => undefined);
}
