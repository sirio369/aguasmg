package br.com.aguasmg.rastreio;

import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;
import android.database.sqlite.SQLiteOpenHelper;

import java.util.ArrayList;
import java.util.List;

/**
 * Fila offline das posições (SQLite no armazenamento "do aparelho", que já está disponível antes do primeiro
 * desbloqueio). Cada posição entra aqui antes de ir para o servidor e só sai depois do HTTP 200.
 */
class Fila extends SQLiteOpenHelper {
    static final int MAXIMO = 30_000; // ~3 semanas a 1/min; passou disso, descarta as mais antigas

    static class Item { final long id; final String json; Item(long id, String json) { this.id = id; this.json = json; } }

    Fila(Context ctx) { super(ctx, "fila.db", null, 1); }

    @Override public void onCreate(SQLiteDatabase db) {
        db.execSQL("create table pos (id integer primary key autoincrement, js text not null)");
    }
    @Override public void onUpgrade(SQLiteDatabase db, int de, int para) {}

    synchronized void guardar(String json) {
        ContentValues v = new ContentValues();
        v.put("js", json);
        SQLiteDatabase db = getWritableDatabase();
        db.insert("pos", null, v);
        db.execSQL("delete from pos where id <= (select max(id) from pos) - " + MAXIMO);
    }

    synchronized List<Item> primeiras(int n) {
        List<Item> r = new ArrayList<>();
        try (Cursor c = getReadableDatabase().rawQuery("select id, js from pos order by id limit " + n, null)) {
            while (c.moveToNext()) r.add(new Item(c.getLong(0), c.getString(1)));
        }
        return r;
    }

    synchronized void apagarAte(long id) {
        getWritableDatabase().execSQL("delete from pos where id <= " + id);
    }

    synchronized long tamanho() {
        try (Cursor c = getReadableDatabase().rawQuery("select count(*) from pos", null)) {
            return c.moveToFirst() ? c.getLong(0) : 0;
        }
    }
}
