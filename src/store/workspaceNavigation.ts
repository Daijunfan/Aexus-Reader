import { useAexusStore, type AppRoute } from "./useAexusStore";

// A workbook may defer a route while its editor flushes or asks about unsaved changes.
// Associate the command with that exact destination until React commits the new owner.
type RouteAction = { run: () => void; fail?: (error: Error) => void };
const afterMount = new WeakMap<AppRoute, RouteAction>();

export function navigateThen(route: AppRoute, action: () => void, fail?: (error: Error) => void) {
  afterMount.set(route, {run:action, fail});
  useAexusStore.getState().setRoute(route);
}

let mounted: { route: AppRoute; error?: Error | null } | undefined;

export function isWorkspaceMounted(route: AppRoute): boolean {
  if (route !== useAexusStore.getState().route) throw new Error("Workspace navigation changed");
  if (mounted?.route !== route) return false;
  if (mounted.error) throw mounted.error;
  return true;
}

export function releaseWorkspace(route: AppRoute) {
  if (mounted?.route === route) mounted = undefined;
}

export function deliverRouteAction(route: AppRoute, error?: Error | null) {
  mounted = {route, error};
  const action = afterMount.get(route);
  afterMount.delete(route);
  if (error) action?.fail?.(error);
  else action?.run();
}
