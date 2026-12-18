// Service keys at rest: AES-256-GCM, key derived (HKDF-SHA256) from FALL_KEY_ENCRYPTION_SECRET.
// The device, service and key version are bound as associated data, so a
// ciphertext cannot be moved to another robot, service or version.
const SERVICE_INFO = new TextEncoder().encode("malbut-service-key-v1");

async function deriveKey(secret: string, info: BufferSource) {
  if (typeof secret !== "string" || secret.length < 32) throw new Error("SERVICE_KEY_SECRET_MISSING");
  const material = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), "HKDF", false, ["deriveKey"]);
  return crypto.subtle.deriveKey(
    { name: "HKDF", hash: "SHA-256", salt: new Uint8Array(32), info },
    material, { name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"],
  );
}

async function seal(value: string, info: BufferSource, aad: string, secret: string) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const sealed = new Uint8Array(await crypto.subtle.encrypt(
    { name: "AES-GCM", iv, additionalData: new TextEncoder().encode(aad) },
    await deriveKey(secret, info), new TextEncoder().encode(value),
  ));
  return `v1.${Buffer.from(iv).toString("base64url")}.${Buffer.from(sealed).toString("base64url")}`;
}

async function open(value: string, info: BufferSource, aad: string, secret: string) {
  const [format, iv, sealed] = value.split(".");
  if (format !== "v1" || !iv || !sealed || Buffer.from(iv, "base64url").length !== 12 ||
      Buffer.from(sealed, "base64url").length <= 16) throw new Error("SERVICE_KEY_CIPHERTEXT_INVALID");
  const clear = await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: Buffer.from(iv, "base64url"), additionalData: new TextEncoder().encode(aad) },
    await deriveKey(secret, info), Buffer.from(sealed, "base64url"),
  );
  return new TextDecoder("utf-8", { fatal: true }).decode(clear);
}

/** OpenAI (대화) and KMA (날씨) keys: AES-256-GCM bound to device, service and key version. */
export async function encryptServiceKey(apiKey: string, deviceId: string, service: string, version: number, secret: string) {
  return seal(apiKey, SERVICE_INFO, `${deviceId}:${service}:${version}`, secret);
}

export async function decryptServiceKey(value: string, deviceId: string, service: string, version: number, secret: string) {
  return open(value, SERVICE_INFO, `${deviceId}:${service}:${version}`, secret);
}
