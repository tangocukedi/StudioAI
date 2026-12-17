import sqlalchemy as sa
from alembic import op

revision = "0007_remove_video_budget"
down_revision = "0006_video_budget"


def upgrade() -> None:
    op.drop_table("video_budget")
    op.drop_column("generation_jobs", "estimate_cents")


def downgrade() -> None:
    op.add_column("generation_jobs", sa.Column("estimate_cents", sa.Integer(), nullable=True))
    budget = op.create_table(
        "video_budget",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("limit_cents", sa.Integer(), nullable=False),
    )
    op.bulk_insert(budget, [{"id": 1, "limit_cents": 1200}])
