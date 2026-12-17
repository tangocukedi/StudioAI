import sqlalchemy as sa
from alembic import op

revision = "0004_swap_strength"
down_revision = "0003_video_frames"


def upgrade() -> None:
    op.add_column("generation_jobs", sa.Column("swap_strength", sa.Float(), nullable=True))


def downgrade() -> None:
    op.drop_column("generation_jobs", "swap_strength")
