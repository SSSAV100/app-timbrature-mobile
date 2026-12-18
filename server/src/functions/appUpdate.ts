import { app, HttpRequest, HttpResponseInit } from '@azure/functions';
import {
  BlobSASPermissions,
  BlobServiceClient,
  SASProtocol,
  generateBlobSASQueryParameters,
  StorageSharedKeyCredential,
} from '@azure/storage-blob';
import { verifyToken } from '../lib/token';

// Aggiornamenti dell'app Android (18.12.2026, app 0.23.0): l'APK non è su Play Store.
// Contenitore privato "apk" nell'archivio della Function (AzureWebJobsStorage):
// - latest.json = { "version": "0.23.0", "build": 62, "minBuild": 62, "file": "SolTime-0.23.0-62.apk", "notes": "..." }
// - i file APK.
// Solo con il pass dell'app (login utente e password):
// - GET /api/app/latest   -> latest.json (senza il nome del file);
// - GET /api/app/download -> { url }: link di sola lettura all'APK, valido 15 minuti.

const CONTAINER = 'apk';

interface Latest {
  version: string;
  build: number;
  minBuild?: number;
  file: string;
  notes?: string;
}

function storage(): { service: BlobServiceClient; credential: StorageSharedKeyCredential } {
  const cs = process.env.AzureWebJobsStorage ?? '';
  const part = (k: string) => cs.split(';').find((p) => p.startsWith(`${k}=`))?.slice(k.length + 1) ?? '';
  const credential = new StorageSharedKeyCredential(part('AccountName'), part('AccountKey'));
  return { service: BlobServiceClient.fromConnectionString(cs), credential };
}

async function readLatest(service: BlobServiceClient): Promise<Latest | null> {
  const blob = service.getContainerClient(CONTAINER).getBlobClient('latest.json');
  if (!(await blob.exists())) return null;
  const buffer = await blob.downloadToBuffer();
  return JSON.parse(buffer.toString('utf8')) as Latest;
}

async function handler(request: HttpRequest): Promise<HttpResponseInit> {
  if (!verifyToken(request.headers.get('authorization'))) {
    return { status: 401, jsonBody: { error: 'Sessione scaduta, rifare il login.' } };
  }
  const { service, credential } = storage();
  const latest = await readLatest(service);
  if (!latest) return { status: 404, jsonBody: { error: 'Nessuna versione pubblicata.' } };

  if (request.params.action === 'latest') {
    return {
      jsonBody: { version: latest.version, build: latest.build, minBuild: latest.minBuild ?? 0, notes: latest.notes ?? '' },
    };
  }
  if (request.params.action === 'download') {
    const sas = generateBlobSASQueryParameters(
      {
        containerName: CONTAINER,
        blobName: latest.file,
        permissions: BlobSASPermissions.parse('r'),
        startsOn: new Date(Date.now() - 5 * 60 * 1000),
        expiresOn: new Date(Date.now() + 15 * 60 * 1000),
        protocol: SASProtocol.Https,
        contentDisposition: `attachment; filename="${latest.file}"`,
        contentType: 'application/vnd.android.package-archive',
      },
      credential,
    ).toString();
    const url = `${service.getContainerClient(CONTAINER).getBlobClient(latest.file).url}?${sas}`;
    return { jsonBody: { url, version: latest.version } };
  }
  return { status: 404, jsonBody: { error: 'Risorsa non disponibile.' } };
}

app.http('appUpdate', {
  methods: ['GET'],
  authLevel: 'anonymous',
  route: 'app/{action}',
  handler,
});
