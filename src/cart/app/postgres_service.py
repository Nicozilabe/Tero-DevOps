from datetime import datetime, timezone
import json
import threading
import time
import psycopg2
import psycopg2.extras
from app.models import Item, Cart
from app.service import CartService
from app.config import settings


def _log(level: str, event: str, **meta: object) -> None:
    print(
        json.dumps(
            {
                "timestamp": datetime.now(timezone.utc).isoformat(),
                "level": level,
                "service": "cart",
                "event": event,
                **meta,
            }
        ),
        flush=True,
    )


class PostgresCartService(CartService):
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._conn = self._connect_with_retry()

    def _connect(self):
        conn = psycopg2.connect(
            host=settings.postgres_host,
            port=settings.postgres_port,
            dbname=settings.postgres_db,
            user=settings.postgres_user,
            password=settings.postgres_password,
            sslmode=settings.postgres_sslmode,
            connect_timeout=5,
        )
        conn.autocommit = True
        return conn

    def _connect_with_retry(self, attempts: int = 6, delay_seconds: int = 3):
        last_error: Exception | None = None
        for attempt in range(1, attempts + 1):
            try:
                return self._connect()
            except psycopg2.OperationalError as exc:
                last_error = exc
                _log("warn", "waiting_for_postgres", attempt=attempt, error=str(exc))
                if attempt < attempts:
                    time.sleep(delay_seconds)
        if last_error is not None:
            raise last_error
        raise RuntimeError("Failed to connect to PostgreSQL")

    def _close_quietly(self) -> None:
        if self._conn is None:
            return
        try:
            self._conn.close()
        except psycopg2.Error as exc:
            _log("warn", "postgres_close_failed", error=str(exc))
        finally:
            self._conn = None

    def _ensure_conn(self):
        if self._conn is None or self._conn.closed != 0:
            self._conn = self._connect()
        return self._conn

    def _run(self, fn):
        with self._lock:
            try:
                return fn(self._ensure_conn())
            except (psycopg2.OperationalError, psycopg2.InterfaceError) as exc:
                _log("warn", "postgres_reconnecting", error=str(exc))
                self._close_quietly()
                return fn(self._ensure_conn())

    def is_healthy(self) -> bool:
        def _ping(conn) -> bool:
            with conn.cursor() as cur:
                cur.execute("SELECT 1")
                cur.fetchone()
            return True

        try:
            return self._run(_ping)
        except psycopg2.Error as exc:
            _log("error", "db_healthcheck_failed", error=str(exc))
            return False

    def get(self, customer_id: str) -> Cart:
        return Cart(customerId=customer_id, items=self.get_items(customer_id))

    def delete(self, customer_id: str) -> None:
        def _op(conn) -> None:
            with conn.cursor() as cur:
                cur.execute("DELETE FROM cart_items WHERE customer_id = %s", (customer_id,))

        self._run(_op)

    def merge(self, customer_id: str, session_id: str) -> None:
        for item in self.get_items(session_id):
            self.add_item(customer_id, item)
        self.delete(session_id)

    def get_items(self, customer_id: str) -> list[Item]:
        def _op(conn) -> list[Item]:
            with conn.cursor(cursor_factory=psycopg2.extras.RealDictCursor) as cur:
                cur.execute(
                    "SELECT item_id, quantity, unit_price FROM cart_items WHERE customer_id = %s",
                    (customer_id,),
                )
                return [
                    Item(itemId=r["item_id"], quantity=r["quantity"], unitPrice=r["unit_price"])
                    for r in cur.fetchall()
                ]

        return self._run(_op)

    def add_item(self, customer_id: str, item: Item) -> Item:
        def _op(conn) -> Item:
            with conn.cursor() as cur:
                cur.execute(
                    """
                    INSERT INTO cart_items (customer_id, item_id, quantity, unit_price)
                    VALUES (%s, %s, %s, %s)
                    ON CONFLICT (customer_id, item_id)
                    DO UPDATE SET quantity = EXCLUDED.quantity, unit_price = EXCLUDED.unit_price
                    """,
                    (customer_id, item.itemId, item.quantity, item.unitPrice),
                )
            return item

        return self._run(_op)

    def update_item(self, customer_id: str, item: Item) -> Item | None:
        def _op(conn) -> Item | None:
            with conn.cursor() as cur:
                cur.execute(
                    """
                    UPDATE cart_items SET quantity = %s, unit_price = %s
                    WHERE customer_id = %s AND item_id = %s
                    """,
                    (item.quantity, item.unitPrice, customer_id, item.itemId),
                )
                return item if cur.rowcount > 0 else None

        return self._run(_op)

    def get_item(self, customer_id: str, item_id: str) -> Item | None:
        def _op(conn) -> Item | None:
            with conn.cursor(cursor_factory=psycopg2.extras.RealDictCursor) as cur:
                cur.execute(
                    "SELECT item_id, quantity, unit_price FROM cart_items WHERE customer_id = %s AND item_id = %s",
                    (customer_id, item_id),
                )
                r = cur.fetchone()
                return Item(itemId=r["item_id"], quantity=r["quantity"], unitPrice=r["unit_price"]) if r else None

        return self._run(_op)

    def delete_item(self, customer_id: str, item_id: str) -> None:
        def _op(conn) -> None:
            with conn.cursor() as cur:
                cur.execute(
                    "DELETE FROM cart_items WHERE customer_id = %s AND item_id = %s",
                    (customer_id, item_id),
                )

        self._run(_op)
