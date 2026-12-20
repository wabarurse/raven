import { UNREACHABLE_TEXT } from "../../net/status";
import type { Secret } from "../../store/settings";
import type { Hnote, HnotePage, Link, LinkBody } from "../../net/remote";

export type RemoteError = { message: string; tokenRejected: boolean };

export const UNREACHABLE = UNREACHABLE_TEXT;

export type Answer<T> = { ok: true; data: T } | { ok: false; error: RemoteError };

export type RemoteRequest =
  | { t: "hnotes" }
  | { t: "hnote"; id: string }
  | { t: "pages"; id: string }
  | { t: "preview"; key: string; url: string }
  | { t: "bookmarkHnote"; id: string; on: boolean }
  | { t: "links" }
  | { t: "linksFor"; kind: string; id: string }
  | { t: "createLink"; body: LinkBody }
  | { t: "deleteLink"; id: string }
  | { t: "setServer"; server: string }
  | { t: "setToken"; token: Secret };

export type RemoteEvent =
  | { t: "hnotes"; answer: Answer<Hnote[]> }
  | { t: "hnote"; id: string; answer: Answer<Hnote> }
  | { t: "pages"; id: string; answer: Answer<HnotePage[]> }
  | { t: "preview"; key: string; answer: Answer<string> }
  | { t: "bookmarked"; id: string; answer: Answer<Hnote> }
  | { t: "links"; answer: Answer<Link[]> }
  | { t: "linksFor"; kind: string; id: string; answer: Answer<Link[]> }
  | { t: "linkCreated"; answer: Answer<Link> }
  | { t: "linkDeleted"; id: string; answer: Answer<null> };
