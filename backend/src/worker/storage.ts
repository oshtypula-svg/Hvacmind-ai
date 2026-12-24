import { HttpError } from "./http.ts";

/** Supabase Storage calls made with the secret key (Worker only). */
export class Storage {
  private readonly base: string;
  private readonly headers: Record<string, string>;
  private readonly fetchImpl: typeof fetch;

  constructor(cfg: { url: string; secretKey: string; fetchImpl?: typeof fetch }) {
    this.base = `${cfg.url.replace(/\/+$/, "")}/storage/v1`;
    this.headers = { apikey: cfg.secretKey };
    if (cfg.secretKey.startsWith("eyJ")) this.headers.authorization = `Bearer ${cfg.secretKey}`;
    this.fetchImpl = cfg.fetchImpl ?? fetch;
  }

  /** Signed upload URL for one object; the client PUTs the bytes directly to Supabase. */
  async signUpload(bucket: string, path: string): Promise<string> {
    const res = await this.fetchImpl(`${this.base}/object/upload/sign/${bucket}/${path}`, { method: "POST", headers: this.headers });
    if (!res.ok) throw this.fail("sign", res.status);
    const body = (await res.json()) as { url?: string };
    if (!body.url) throw this.fail("sign", 502);
    return `${this.base}${body.url}`;
  }

  async download(bucket: string, path: string, maxBytes: number): Promise<Uint8Array | null> {
    const res = await this.fetchImpl(`${this.base}/object/${bucket}/${path}`, { headers: this.headers });
    if (res.status === 404 || res.status === 400) return null;
    if (!res.ok) throw this.fail("download", res.status);
    const declared = Number(res.headers.get("content-length") ?? "0");
    if (declared > maxBytes) return null;
    const bytes = new Uint8Array(await res.arrayBuffer());
    return bytes.byteLength > maxBytes ? null : bytes;
  }

  async remove(bucket: string, paths: string[]): Promise<void> {
    if (!paths.length) return;
    const res = await this.fetchImpl(`${this.base}/object/${bucket}`, {
      method: "DELETE", headers: { ...this.headers, "content-type": "application/json" }, body: JSON.stringify({ prefixes: paths }),
    });
    if (!res.ok) throw this.fail("remove", res.status);
  }

  private fail(op: string, status: number): HttpError {
    console.error(JSON.stringify({ level: "error", storage: op, status }));
    return new HttpError("internal", "File storage request failed.");
  }
}
