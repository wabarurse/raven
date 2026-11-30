export type NodeType = string;
export type GraphNode = {
    id: string;
    label: string;
    type: NodeType;
    val: number;
    degree?: number;
    missing?: boolean;
    tags?: string[];
    color?: string;
};
export type GraphLink = {
    source: string;
    target: string;
    directed?: boolean;
};
