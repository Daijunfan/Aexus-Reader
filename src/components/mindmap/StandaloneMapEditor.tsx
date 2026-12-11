import { forwardRef } from "react";
import type { Workbook } from "../../types/aexus";
import { WorkbookEditor, type MindMapWorkspaceHandle } from "./MindMapWorkspace";

export const StandaloneMapEditor=forwardRef<MindMapWorkspaceHandle,{workbook:Workbook;onChange:(w:Workbook)=>void;filePath?:string;isDirty?:()=>boolean}>(
  function StandaloneMapEditor({workbook,onChange,filePath,isDirty},ref) {
    return <WorkbookEditor ref={ref} workbook={workbook} onChange={onChange} filePath={filePath} isDirty={isDirty}/>;
  }
);
