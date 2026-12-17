import sqlalchemy as sa
from alembic import op

revision = "0008_video_resolution"
down_revision = "0007_remove_video_budget"


def upgrade() -> None:
    op.add_column("generation_jobs", sa.Column("resolution", sa.String(), nullable=True))


def downgrade() -> None:
    op.drop_column("generation_jobs", "resolution")
