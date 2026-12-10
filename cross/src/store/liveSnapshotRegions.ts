// Keep the most recent workspace measurement until the shell has collected final snapshot bounds.
let measurement: {requestID: string; regions: Map<string,Element>} | undefined;

export function publishSnapshotRegions(requestID: string, regions: ReadonlyMap<string,Element>) {
  measurement = {requestID, regions:new Map(regions)};
}

export function takeSnapshotRegions(requestID: string): ReadonlyMap<string,Element> {
  if (!measurement || measurement.requestID !== requestID) return new Map<string,Element>();
  const {regions} = measurement;
  measurement = undefined;
  return regions;
}
