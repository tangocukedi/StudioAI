import sqlalchemy as sa
from alembic import op

revision = "0005_video_quality"
down_revision = "0004_swap_strength"


def upgrade() -> None:
    op.add_column("generation_jobs", sa.Column("quality", sa.String(), nullable=True))
    op.execute("UPDATE generation_jobs SET quality = 'standard' WHERE kind = 'video'")


def downgrade() -> None:
    op.drop_column("generation_jobs", "quality")
