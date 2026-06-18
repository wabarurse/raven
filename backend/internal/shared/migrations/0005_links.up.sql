CREATE TABLE links (
    id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    entity_a_type TEXT NOT NULL,
    entity_a_id   UUID NOT NULL,
    entity_b_type TEXT NOT NULL,
    entity_b_id   UUID NOT NULL,
    CONSTRAINT links_entity_a_type_check CHECK (entity_a_type IN ('note','hnote','todo','event','habit','file','email')),
    CONSTRAINT links_entity_b_type_check CHECK (entity_b_type IN ('note','hnote','todo','event','habit','file','email')),
    CONSTRAINT links_no_self_link CHECK (NOT (entity_a_type = entity_b_type AND entity_a_id = entity_b_id)),
    CONSTRAINT links_ordered_pair CHECK (
        entity_a_type < entity_b_type
        OR (entity_a_type = entity_b_type AND entity_a_id < entity_b_id)
    )
);

CREATE UNIQUE INDEX links_pair_idx ON links(entity_a_type, entity_a_id, entity_b_type, entity_b_id);
CREATE INDEX links_a_idx ON links(entity_a_type, entity_a_id);
CREATE INDEX links_b_idx ON links(entity_b_type, entity_b_id);
