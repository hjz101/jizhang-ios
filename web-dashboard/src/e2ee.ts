const PREFIX = 'E2EE:v1:';

function base64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) {
    bytes[i] = bin.charCodeAt(i);
  }
  return bytes;
}

export function isEncryptedPayload(payload: string): boolean {
  return payload.startsWith(PREFIX);
}

/**
 * Mirrors iOS LedgerCore SyncPayloadCrypto.swift byte-for-byte:
 * HKDF-SHA256(ikm: UTF8(passphrase), salt: "jizhang-e2ee-v1:" + roomCode, info: "sync-payload-aes256gcm")
 * AES-256-GCM over combined(nonce12 || ciphertext || tag16).
 */
export async function decryptE2EEPayload(
  wireText: string,
  passphrase: string,
  roomCode: string
): Promise<string> {
  if (!wireText.startsWith(PREFIX)) {
    throw new Error('数据未包含 E2EE:v1: 密文前缀');
  }
  const combined = base64ToBytes(wireText.slice(PREFIX.length));
  if (combined.length <= 28) {
    throw new Error('密文长度无效');
  }
  const nonce = combined.slice(0, 12);
  const cipherAndTag = combined.slice(12);

  const enc = new TextEncoder();
  const baseKey = await crypto.subtle.importKey(
    'raw',
    enc.encode(passphrase),
    'HKDF',
    false,
    ['deriveKey']
  );

  const aesKey = await crypto.subtle.deriveKey(
    {
      name: 'HKDF',
      hash: 'SHA-256',
      salt: enc.encode(`jizhang-e2ee-v1:${roomCode.trim()}`),
      info: enc.encode('sync-payload-aes256gcm'),
    },
    baseKey,
    { name: 'AES-GCM', length: 256 },
    false,
    ['decrypt']
  );

  const plainBuffer = await crypto.subtle.decrypt(
    { name: 'AES-GCM', iv: nonce },
    aesKey,
    cipherAndTag
  );
  return new TextDecoder().decode(plainBuffer);
}
