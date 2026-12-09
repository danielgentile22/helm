import { fetchJson } from "./api";

interface LoginOptions {
  challengeId: string;
  options: {
    rpId: string;
    challenge: string;
    userVerification: UserVerificationRequirement;
    allowCredentials?: { type: "public-key"; id: string }[];
  };
}

function fromBase64url(text: string): ArrayBuffer {
  const base64 = text.replace(/-/g, "+").replace(/_/g, "/").padEnd(Math.ceil(text.length / 4) * 4, "=");
  const bytes = Uint8Array.from(atob(base64), (c) => c.charCodeAt(0));
  return bytes.buffer;
}

function toBase64url(buffer: ArrayBuffer): string {
  let binary = "";
  for (const byte of new Uint8Array(buffer)) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/** The passkey sign in ceremony. Resolves to null on success (the server set the cookie), else what went wrong. */
export async function signIn(): Promise<string | null> {
  if (!("credentials" in navigator) || typeof PublicKeyCredential === "undefined") {
    return "This browser cannot use passkeys. Open helm in Safari or Chrome.";
  }
  const begun = await fetchJson<LoginOptions>("/auth/login/options", {});
  if (begun.state !== "ready") return begun.detail;
  const { challengeId, options } = begun.data;

  const publicKey: PublicKeyCredentialRequestOptions = {
    rpId: options.rpId,
    challenge: fromBase64url(options.challenge),
    userVerification: options.userVerification,
  };
  if (options.allowCredentials !== undefined) {
    publicKey.allowCredentials = options.allowCredentials.map((c) => ({ type: c.type, id: fromBase64url(c.id) }));
  }

  let credential: Credential | null;
  try {
    credential = await navigator.credentials.get({ publicKey });
  } catch (e) {
    const why = e instanceof Error ? e.message : String(e);
    return `The passkey was not used (${why}). Try again.`;
  }
  if (!(credential instanceof PublicKeyCredential)) return "The browser returned no passkey. Try again.";
  const response = credential.response as AuthenticatorAssertionResponse;

  const verified = await fetchJson<{ label: string }>("/auth/login/verify", {
    challengeId,
    credential: {
      id: credential.id,
      rawId: toBase64url(credential.rawId),
      type: credential.type,
      response: {
        clientDataJSON: toBase64url(response.clientDataJSON),
        authenticatorData: toBase64url(response.authenticatorData),
        signature: toBase64url(response.signature),
        userHandle: response.userHandle === null ? null : toBase64url(response.userHandle),
      },
    },
  });
  return verified.state === "ready" ? null : verified.detail;
}

interface RegisterOptions {
  challengeId: string;
  options: {
    rp: { id: string; name: string };
    user: { id: string; name: string; displayName: string };
    challenge: string;
    pubKeyCredParams: PublicKeyCredentialParameters[];
    authenticatorSelection: AuthenticatorSelectionCriteria;
    attestation: AttestationConveyancePreference;
    excludeCredentials?: { type: "public-key"; id: string }[];
  };
}

/** The passkey enrollment ceremony, gated by the one shot token from `serve.py --enroll`.
 *  Resolves to null on success (the server set the cookie), else what went wrong. */
export async function enroll(token: string, label: string): Promise<string | null> {
  if (!("credentials" in navigator) || typeof PublicKeyCredential === "undefined") {
    return "This browser cannot use passkeys. Open the link in Safari or Chrome.";
  }
  const begun = await fetchJson<RegisterOptions>("/auth/register/options", { token });
  if (begun.state !== "ready") return begun.detail;
  const { challengeId, options } = begun.data;

  const publicKey: PublicKeyCredentialCreationOptions = {
    rp: options.rp,
    user: { ...options.user, id: fromBase64url(options.user.id) },
    challenge: fromBase64url(options.challenge),
    pubKeyCredParams: options.pubKeyCredParams,
    authenticatorSelection: options.authenticatorSelection,
    attestation: options.attestation,
    excludeCredentials: (options.excludeCredentials ?? []).map((c) => ({ type: c.type, id: fromBase64url(c.id) })),
  };

  let credential: Credential | null;
  try {
    credential = await navigator.credentials.create({ publicKey });
  } catch (e) {
    // excludeCredentials matched: a helm passkey already reached this device, usually
    // through iCloud Keychain from another one, so signing in is all that is left.
    if (e instanceof DOMException && e.name === "InvalidStateError") {
      return "This device already has a helm passkey, likely synced from another device. Open helm and sign in with it.";
    }
    const why = e instanceof Error ? e.message : String(e);
    return `No passkey was made (${why}). Try again.`;
  }
  if (!(credential instanceof PublicKeyCredential)) return "The browser returned no passkey. Try again.";
  const response = credential.response as AuthenticatorAttestationResponse;

  const saved = await fetchJson<{ label: string }>("/auth/register/verify", {
    token,
    challengeId,
    label,
    credential: {
      id: credential.id,
      rawId: toBase64url(credential.rawId),
      type: credential.type,
      response: {
        clientDataJSON: toBase64url(response.clientDataJSON),
        attestationObject: toBase64url(response.attestationObject),
        transports: response.getTransports?.() ?? [],
      },
    },
  });
  return saved.state === "ready" ? null : saved.detail;
}
