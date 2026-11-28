"""Quiz attempts taken offline on a phone are saved once (Phase 10.14).

Revision ID: f1c6b8a4d2e7
Revises: e4b9d1f6a2c7
Create Date: 2026-11-03

"""

from collections.abc import Sequence

import sqlalchemy as sa

from alembic import op

revision: str = "f1c6b8a4d2e7"
down_revision: str | None = "e4b9d1f6a2c7"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    with op.batch_alter_table("quiz_attempts", schema=None) as batch_op:
        batch_op.add_column(sa.Column("client_attempt_id", sa.String(length=64), nullable=True))
        batch_op.create_unique_constraint(
            "uq_quiz_attempts_client_id", ["quiz_id", "client_attempt_id"]
        )


def downgrade() -> None:
    with op.batch_alter_table("quiz_attempts", schema=None) as batch_op:
        batch_op.drop_constraint("uq_quiz_attempts_client_id", type_="unique")
        batch_op.drop_column("client_attempt_id")
