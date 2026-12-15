import type { RemoteError, RemoteEvent, RemoteRequest } from "../app/remote/types";
import { UNREACHABLE } from "../app/remote/types";
import { dataUri, pictureExtension } from "../core/dataUri";
import { apiErrorText, isTokenRejected, type ApiClient, type ApiError } from "../net/api";
import * as handwritten from "../net/handwritten";
import * as remote from "../net/remote";
import type { Result } from "../result";
import { storeErrorText } from "../store/errors";
import type { BlobDir } from "../store/repo";

export function remoteError(e: ApiError): RemoteError {
  return { message: e.t === "network" ? UNREACHABLE : apiErrorText(e), tokenRejected: isTokenRejected(e) };
}

function answer<T>(r: Result<T, ApiError>): { ok: true; data: T } | { ok: false; error: RemoteError } {
  return r.ok ? r : { ok: false, error: remoteError(r.error) };
}

export async function handle(api: ApiClient, blobs: BlobDir, request: RemoteRequest): Promise<RemoteEvent | null> {
  switch (request.t) {
    case "hnotes":
      return { t: "hnotes", answer: answer(await handwritten.listHandwritten(api)) };
    case "hnote":
      return { t: "hnote", id: request.id, answer: answer(await handwritten.getHandwritten(api, request.id)) };
    case "pages":
      return { t: "pages", id: request.id, answer: answer(await handwritten.handwrittenPages(api, request.id)) };
    case "preview": {
      const inline = dataUri(request.url);
      const fetched: Result<Uint8Array, ApiError> = inline !== null ? { ok: true, data: inline[1] } : await remote.hnoteImage(api, request.url);
      if (!fetched.ok) {
        return { t: "preview", key: request.key, answer: { ok: false, error: remoteError(fetched.error) } };
      }
      const rel = `${request.key}.${pictureExtension(fetched.data)}`;
      const written = blobs.write(rel, fetched.data);
      return { t: "preview", key: request.key, answer: written.ok ? { ok: true, data: rel } : { ok: false, error: { message: storeErrorText(written.error), tokenRejected: false } } };
    }
    case "bookmarkHnote":
      if (handwritten.isInkNotebook(api, request.id)) {
        return { t: "bookmarked", id: request.id, answer: answer(handwritten.inkBookmarkRefused()) };
      }
      return { t: "bookmarked", id: request.id, answer: answer(await remote.bookmarkHnote(api, request.id, request.on)) };
    case "links":
      return { t: "links", answer: answer(await remote.listLinks(api)) };
    case "linksFor":
      return { t: "linksFor", kind: request.kind, id: request.id, answer: answer(await remote.linksFor(api, request.kind, request.id)) };
    case "createLink":
      return { t: "linkCreated", answer: answer(await remote.createLink(api, request.body)) };
    case "deleteLink":
      return { t: "linkDeleted", id: request.id, answer: answer(await remote.deleteLink(api, request.id)) };
    case "setServer":
      api.setBase(request.server);
      return null;
    case "setToken":
      api.setToken(request.token);
      return null;
  }
}
