import type { Link } from "../net/remote";

export class LinksState {
  all: Link[] | null = null;
  seenFiles = 0;
  allLoading = false;
  allAt: number | null = null;
  allError = false;
}
