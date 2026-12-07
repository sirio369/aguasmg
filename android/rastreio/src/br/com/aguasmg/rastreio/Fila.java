package br.com.aguasmg.rastreio;

import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;
import android.database.sqlite.SQLiteOpenHelper;

import java.util.ArrayList;
import java.util.List;

/**
 * Fila offline das posições e dos eventos do celular (SQLite no armazenamento "do aparelho", que já está disponível
 * antes do primeiro desbloqueio). Cada item entra aqui antes de ir para o servidor e só sai depois do HTTP 200.
 * Tabelas: pos (posições) e ev (eventos: localização desligada, celular ligado… — desde a 1.2).
 */
class Fila extends SQLiteOpenHelper {
    static final int MAXIMO = 30_000; // ~3 semanas a 1/min; passou disso, descarta as mais antigas

    static class Item { final long id; final String json; Item(long id, String json) { this.id = id; this.json = json; } }

    static final String POS = "pos", EV = "ev";

    Fila(Context ctx) { super(ctx, "fila.db", null, 2); }

    @Override public void onCreate(SQLiteDatabase db) {
        db.execSQL("create table pos (id integer primary key autoincrement, js text not null)");
        db.execSQL("create table ev (id integer primary key autoincrement, js text not null)");
    }
    @Override public void onUpgrade(SQLiteDatabase db, int de, int para) {
        if (de < 2) db.execSQL("create table if not exists ev (id integer primary key autoincrement, js text not null)");
    }

    synchronized void guardar(String json) { guardar(POS, json); }

    synchronized void guardar(String tabela, String json) {
        ContentValues v = new ContentValues();
        v.put("js", json);
        SQLiteDatabase db = getWritableDatabase();
        db.insert(tabela, null, v);
        db.execSQL("delete from " + tabela + " where id <= (select max(id) from " + tabela + ") - " + MAXIMO);
    }

    synchronized List<Item> primeiras(int n) { return primeiras(POS, n); }

    synchronized List<Item> primeiras(String tabela, int n) {
        List<Item> r = new ArrayList<>();
        try (Cursor c = getReadableDatabase().rawQuery("select id, js from " + tabela + " order by id limit " + n, null)) {
            while (c.moveToNext()) r.add(new Item(c.getLong(0), c.getString(1)));
        }
        return r;
    }

    synchronized void apagarAte(long id) { apagarAte(POS, id); }

    synchronized void apagarAte(String tabela, long id) {
        getWritableDatabase().execSQL("delete from " + tabela + " where id <= " + id);
    }

    synchronized long tamanho() { return tamanho(POS); }

    synchronized long tamanho(String tabela) {
        try (Cursor c = getReadableDatabase().rawQuery("select count(*) from " + tabela, null)) {
            return c.moveToFirst() ? c.getLong(0) : 0;
        }
    }
}
