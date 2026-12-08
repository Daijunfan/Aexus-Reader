import { useAexusStore, type AppRoute } from "./useAexusStore";

// A workbook may defer a route while its editor flushes or asks about unsaved changes.
// Associate the command with that exact destination until React commits the new owner.
const afterMount = new WeakMap<AppRoute, () => void>();

export function navigateThen(route: AppRoute, action: () => void) {
  afterMount.set(route, action);
  useAexusStore.getState().setRoute(route);
}

export function deliverRouteAction(route: AppRoute) {
  const action = afterMount.get(route);
  afterMount.delete(route);
  action?.();
}
