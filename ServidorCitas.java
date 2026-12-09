import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.math.BigDecimal;
import java.math.RoundingMode;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.ResultSetMetaData;
import java.sql.SQLException;
import java.time.DayOfWeek;
import java.time.Duration;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.LocalTime;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.Collection;
import java.util.HashMap;
import java.util.HashSet;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executors;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Servidor de la Clínica Lindavista: sirve la página (index.html) y la API que habla con la base SQLite.
 *
 * Ejecutar (Java 17+ y sqlite-jdbc.jar en la misma carpeta):
 *   java -cp sqlite-jdbc.jar ServidorCitas.java [lindavista.db] [puerto]
 * Abrir http://localhost:7070
 *
 * Las reglas que dependen de la hora (ventana 48 h-3 meses, plazo de 8 h, reembolso por días hábiles)
 * viven aquí; las que no (empalmes, jornada, costo, pagos duplicados, bitácora) las hace cumplir la base.
 */
public class ServidorCitas {
    static final DateTimeFormatter F = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss");
    static final String ACT = "('AGENDADA_PENDIENTE_PAGO','PAGADA_PENDIENTE_ATENDER')";
    static final Object LOCK = new Object();
    static final Map<String, Integer> sesiones = new ConcurrentHashMap<>();
    static final Map<String, String> par = new HashMap<>();
    static final Set<String> feriados = new HashSet<>();
    static final SecureRandom RND = new SecureRandom();
    static Connection cn;
    static Duration offset = Duration.ZERO;

    static class Err extends RuntimeException {
        final int code;

        Err(int code, String msg) {
            super(msg);
            this.code = code;
        }
    }

    static class DbErr extends RuntimeException {
        DbErr(String msg) {
            super(msg);
        }
    }

    // ------------------------------------------------------------------ utilidades
    static LocalDateTime ahora() {
        return LocalDateTime.now(ZoneId.of("America/Mexico_City")).truncatedTo(ChronoUnit.SECONDS).plus(offset);
    }

    static int parInt(String clave) {
        return Integer.parseInt(par.get(clave));
    }

    static List<Map<String, Object>> q(String sql, Object... a) {
        try (PreparedStatement ps = cn.prepareStatement(sql)) {
            for (int i = 0; i < a.length; i++) ps.setObject(i + 1, a[i]);
            try (ResultSet rs = ps.executeQuery()) {
                List<Map<String, Object>> rows = new ArrayList<>();
                ResultSetMetaData m = rs.getMetaData();
                while (rs.next()) {
                    Map<String, Object> r = new LinkedHashMap<>();
                    for (int c = 1; c <= m.getColumnCount(); c++) r.put(m.getColumnLabel(c), rs.getObject(c));
                    rows.add(r);
                }
                return rows;
            }
        } catch (SQLException e) {
            throw new DbErr(e.getMessage());
        }
    }

    static int x(String sql, Object... a) {
        try (PreparedStatement ps = cn.prepareStatement(sql)) {
            for (int i = 0; i < a.length; i++) ps.setObject(i + 1, a[i]);
            return ps.executeUpdate();
        } catch (SQLException e) {
            throw new DbErr(e.getMessage());
        }
    }

    static String s(Object o) {
        return o == null ? null : String.valueOf(o);
    }

    static BigDecimal dec(Object o) {
        return new BigDecimal(String.valueOf(o)).setScale(2, RoundingMode.HALF_UP);
    }

    /** Traduce los errores de la base a mensajes claros para el paciente. */
    static String traducir(String m) {
        if (m.contains("cita.doctor_id, cita.inicio")) return "Ese horario ya no está disponible. Elige otro.";
        if (m.contains("cita.paciente_id, cita.doctor_id")) return "Ya tienes una cita pendiente con este doctor.";
        if (m.contains("cita.paciente_id, cita.inicio")) return "Tienes otra cita que se traslapa con ese horario.";
        if (m.contains("cita.consultorio_id")) return "No hay consultorio libre en ese horario.";
        if (m.contains("pago.cita_folio")) return "La cita ya está pagada; no se genera un segundo pago.";
        int a = m.lastIndexOf('('), z = m.lastIndexOf(')');
        if (m.contains("RAISE") && a >= 0 && z > a) return m.substring(a + 1, z);
        return "No se pudo completar la operación. Intenta de nuevo.";
    }

    static String hash(String pass, String saltHex) {
        try {
            var spec = new javax.crypto.spec.PBEKeySpec(pass.toCharArray(), HexFormat.of().parseHex(saltHex), 120000, 256);
            return HexFormat.of().formatHex(javax.crypto.SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).getEncoded());
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
    }

    static String aleatorio(int bytes) {
        byte[] b = new byte[bytes];
        RND.nextBytes(b);
        return HexFormat.of().formatHex(b);
    }

    static void log(String actor, String evento, String folio, String detalle) {
        x("INSERT INTO bitacora(fecha,actor,evento,folio,detalle) VALUES (?,?,?,?,?)", F.format(ahora()), actor, evento, folio, detalle);
    }

    // ------------------------------------------------------------------ JSON mínimo
    static String j(Object o) {
        if (o == null) return "null";
        if (o instanceof Number || o instanceof Boolean) return o.toString();
        if (o instanceof Map<?, ?> m) {
            StringBuilder sb = new StringBuilder("{");
            for (var e : m.entrySet()) sb.append(sb.length() > 1 ? "," : "").append(j(String.valueOf(e.getKey()))).append(':').append(j(e.getValue()));
            return sb.append('}').toString();
        }
        if (o instanceof Collection<?> c) {
            StringBuilder sb = new StringBuilder("[");
            for (Object e : c) sb.append(sb.length() > 1 ? "," : "").append(j(e));
            return sb.append(']').toString();
        }
        String t = o.toString();
        StringBuilder sb = new StringBuilder("\"");
        for (char ch : t.toCharArray()) {
            switch (ch) {
                case '"' -> sb.append("\\\"");
                case '\\' -> sb.append("\\\\");
                case '\n' -> sb.append("\\n");
                case '\r' -> sb.append("\\r");
                case '\t' -> sb.append("\\t");
                default -> sb.append(ch < 32 ? String.format("\\u%04x", (int) ch) : String.valueOf(ch));
            }
        }
        return sb.append('"').toString();
    }

    static final Pattern KV = Pattern.compile("\"([^\"]+)\"\\s*:\\s*(\"((?:[^\"\\\\]|\\\\.)*)\"|[^,}\\s]+)");

    static Map<String, String> parse(String body) {
        Map<String, String> r = new HashMap<>();
        Matcher m = KV.matcher(body == null ? "" : body);
        while (m.find())
            r.put(m.group(1), m.group(3) != null ? m.group(3).replace("\\\"", "\"").replace("\\n", "\n").replace("\\\\", "\\") : m.group(2));
        return r;
    }

    static Map<String, Object> mapa(Object... kv) {
        Map<String, Object> m = new LinkedHashMap<>();
        for (int i = 0; i < kv.length; i += 2) m.put((String) kv[i], kv[i + 1]);
        return m;
    }

    // ------------------------------------------------------------------ reglas de negocio
    static int expirar() {
        String t = F.format(ahora());
        var vencidas = q("SELECT folio FROM cita WHERE estatus='AGENDADA_PENDIENTE_PAGO' AND vence_pago < ?", t);
        for (var v : vencidas) {
            x("UPDATE cita SET estatus='CANCELADA_FALTA_PAGO' WHERE folio=?", v.get("folio"));
            log("SISTEMA", "CANCELACION_AUTOMATICA", s(v.get("folio")), "Venció el plazo de pago de 8 h; se libera la fecha");
        }
        return vencidas.size();
    }

    static List<LocalDateTime> franjas(String doctorId, LocalDate fecha) {
        var r = q("SELECT t.hora_inicio AS a, t.hora_fin AS b FROM doctor d JOIN turno t ON t.codigo=d.turno "
                + "JOIN doctor_dia dd ON dd.doctor_id=d.id WHERE d.id=? AND d.activo=1 AND dd.dia_semana=?", doctorId, fecha.getDayOfWeek().getValue());
        List<LocalDateTime> out = new ArrayList<>();
        if (r.isEmpty()) return out;
        LocalTime fin = LocalTime.parse(s(r.get(0).get("b")));
        for (LocalTime t = LocalTime.parse(s(r.get(0).get("a"))); !t.plusMinutes(30).isAfter(fin); t = t.plusMinutes(30)) out.add(fecha.atTime(t));
        return out;
    }

    /** Devuelve el motivo del rechazo o null si el horario puede agendarse. */
    static String validar(int paciente, String doctorId, LocalDateTime inicio) {
        LocalDateTime ya = ahora();
        if (q("SELECT 1 FROM doctor WHERE id=? AND activo=1", doctorId).isEmpty()) return "El doctor seleccionado no está disponible.";
        if (inicio.isBefore(ya)) return "No se puede pedir una cita en una fecha pasada.";
        if (inicio.isBefore(ya.plusHours(parInt("ANTICIPACION_MIN_HORAS")))) return "Las citas deben pedirse con al menos 2 días (48 h) de anticipación.";
        if (inicio.isAfter(ya.plusMonths(parInt("ANTICIPACION_MAX_MESES")))) return "Solo puedes agendar con un máximo de 3 meses de anticipación.";
        if (!franjas(doctorId, inicio.toLocalDate()).contains(inicio)) return "Ese horario no está dentro de la jornada del doctor.";
        String t = F.format(inicio);
        if (!q("SELECT 1 FROM cita WHERE doctor_id=? AND inicio=? AND estatus IN " + ACT, doctorId, t).isEmpty()) return "Ese horario ya no está disponible. Elige otro.";
        if (!q("SELECT 1 FROM cita WHERE paciente_id=? AND doctor_id=? AND estatus IN " + ACT, paciente, doctorId).isEmpty()) return "Ya tienes una cita pendiente con este doctor.";
        if (!q("SELECT 1 FROM cita WHERE paciente_id=? AND inicio=? AND estatus IN " + ACT, paciente, t).isEmpty()) return "Tienes otra cita que se traslapa con ese horario.";
        long ocupados = ((Number) q("SELECT COUNT(*) n FROM cita WHERE inicio=? AND estatus IN " + ACT, t).get(0).get("n")).longValue();
        long total = ((Number) q("SELECT COUNT(*) n FROM consultorio WHERE activo=1").get(0).get("n")).longValue();
        return ocupados >= total ? "No hay consultorio libre en ese horario." : null;
    }

    static Map<String, Object> reembolso(Map<String, Object> cita) {
        LocalDateTime ya = ahora();
        LocalDate ini = LocalDateTime.parse(s(cita.get("inicio")), F).toLocalDate();
        int dh = 0;
        for (LocalDate d = ya.toLocalDate().plusDays(1); !d.isAfter(ini); d = d.plusDays(1)) {
            boolean finde = d.getDayOfWeek() == DayOfWeek.SATURDAY || d.getDayOfWeek() == DayOfWeek.SUNDAY;
            if (!finde && !feriados.contains(d.toString())) dh++;
        }
        int pct;
        String pol;
        if ("AGENDADA_PENDIENTE_PAGO".equals(cita.get("estatus"))) {
            pct = 0;
            pol = "Sin pago confirmado: no hay nada que reembolsar";
        } else if (dh >= parInt("DIAS_HABILES_REEMBOLSO_100")) {
            pct = 100;
            pol = "3 o más días hábiles de anticipación";
        } else if (dh == parInt("DIAS_HABILES_REEMBOLSO_50")) {
            pct = 50;
            pol = "2 días hábiles de anticipación";
        } else {
            pct = 0;
            pol = "Menos de 2 días hábiles de anticipación";
        }
        BigDecimal monto = dec(cita.get("costo")).multiply(BigDecimal.valueOf(pct)).divide(BigDecimal.valueOf(100), 2, RoundingMode.HALF_UP);
        return mapa("diasHabiles", dh, "porcentaje", pct, "monto", monto, "politica", pol);
    }

    static final String SEL_CITA = "SELECT c.folio, c.doctor_id AS doctorId, d.nombre AS doctor, e.nombre AS especialidad, c.inicio, c.fin, c.creada, "
            + "c.vence_pago AS vence, c.costo, c.linea_pago AS linea, c.estatus, c.consultorio_id AS consultorio, co.edificio, co.piso, "
            + "p.recibo, p.metodo, p.autorizacion, p.fecha AS pagoFecha, r.porcentaje, r.monto AS reembolsoMonto, r.politica "
            + "FROM cita c JOIN doctor d ON d.id=c.doctor_id JOIN especialidad e ON e.id=d.especialidad_id "
            + "JOIN consultorio co ON co.id=c.consultorio_id LEFT JOIN pago p ON p.cita_folio=c.folio LEFT JOIN reembolso r ON r.cita_folio=c.folio ";

    static Map<String, Object> forma(Map<String, Object> r) {
        Map<String, Object> c = new LinkedHashMap<>(r);
        if (r.get("recibo") != null) c.put("pago", mapa("recibo", r.get("recibo"), "metodo", r.get("metodo"), "autorizacion", r.get("autorizacion"), "fecha", r.get("pagoFecha")));
        if (r.get("porcentaje") != null) c.put("reembolso", mapa("porcentaje", r.get("porcentaje"), "monto", r.get("reembolsoMonto"), "politica", r.get("politica")));
        for (String k : new String[]{"recibo", "metodo", "autorizacion", "pagoFecha", "porcentaje", "reembolsoMonto", "politica"}) c.remove(k);
        return c;
    }

    static Map<String, Object> citaDe(int paciente, String folio) {
        var r = q(SEL_CITA + "WHERE c.folio=? AND c.paciente_id=?", folio, paciente);
        if (r.isEmpty()) throw new Err(404, "No encontramos esa cita en tu cuenta.");
        return forma(r.get(0));
    }

    // ------------------------------------------------------------------ rutas
    static void ruta(HttpExchange ex) throws IOException {
        String path = ex.getRequestURI().getPath(), m = ex.getRequestMethod();
        if (!path.startsWith("/api/")) {
            Path f = Path.of(path.equals("/") ? "index.html" : "x-no-existe");
            if (!Files.exists(f)) throw new Err(404, "No encontrado");
            enviar(ex, 200, "text/html; charset=utf-8", Files.readAllBytes(f));
            return;
        }
        String body = new String(ex.getRequestBody().readAllBytes(), StandardCharsets.UTF_8);
        Map<String, String> b = parse(body);
        String[] p = path.substring(5).split("/");
        Object res;
        synchronized (LOCK) {
            expirar();
            res = despachar(ex, m, p, b);
        }
        enviar(ex, 200, "application/json; charset=utf-8", j(res).getBytes(StandardCharsets.UTF_8));
    }

    static int uid(HttpExchange ex) {
        String h = ex.getRequestHeaders().getFirst("Authorization");
        Integer id = h != null && h.startsWith("Bearer ") ? sesiones.get(h.substring(7)) : null;
        if (id == null) throw new Err(401, "Inicia sesión para continuar.");
        return id;
    }

    static Object despachar(HttpExchange ex, String m, String[] p, Map<String, String> b) {
        String r = p[0];
        if (r.equals("catalogo") && m.equals("GET")) {
            var docs = q("SELECT id,nombre,especialidad,costo,turno,hora_inicio AS horaInicio,hora_fin AS horaFin,dias FROM v_doctor WHERE activo=1 ORDER BY especialidad,turno,nombre");
            for (var d : docs) {
                List<Integer> dias = new ArrayList<>();
                for (String t : s(d.get("dias")).split(",")) dias.add(Integer.parseInt(t.trim()));
                d.put("dias", dias);
            }
            return mapa("especialidades", q("SELECT id,nombre,costo,icono FROM especialidad ORDER BY id"), "doctores", docs);
        }
        if (r.equals("registro") && m.equals("POST")) {
            String nom = b.getOrDefault("nombre", "").trim(), cor = b.getOrDefault("correo", "").trim().toLowerCase(), pass = b.getOrDefault("contrasena", "");
            if (nom.isEmpty()) throw new Err(400, "Escribe tu nombre completo.");
            if (!cor.matches("^[\\w.+-]+@[\\w-]+(\\.[\\w-]+)+$")) throw new Err(400, "El correo no tiene un formato válido, por ejemplo nombre@correo.com.");
            if (pass.length() < 6) throw new Err(400, "La contraseña debe tener al menos 6 caracteres.");
            if (!q("SELECT 1 FROM paciente WHERE correo=?", cor).isEmpty()) throw new Err(409, "Ya existe una cuenta con ese correo. Inicia sesión.");
            String salt = aleatorio(16);
            x("INSERT INTO paciente(nombre,correo,salt,contrasena_hash) VALUES (?,?,?,?)", nom, cor, salt, hash(pass, salt));
            log(nom, "ALTA_PACIENTE", null, "Paciente registrado");
            return mapa("ok", true);
        }
        if (r.equals("login") && m.equals("POST")) {
            var u = q("SELECT id,nombre,correo,salt,contrasena_hash AS h FROM paciente WHERE correo=?", b.getOrDefault("correo", "").trim().toLowerCase());
            boolean ok = !u.isEmpty() && MessageDigest.isEqual(hash(b.getOrDefault("contrasena", ""), s(u.get(0).get("salt"))).getBytes(), s(u.get(0).get("h")).getBytes());
            if (!ok) throw new Err(401, "Correo o contraseña incorrectos. Revísalos e inténtalo otra vez.");
            String tok = aleatorio(24);
            sesiones.put(tok, ((Number) u.get(0).get("id")).intValue());
            return mapa("token", tok, "nombre", u.get(0).get("nombre"), "correo", u.get(0).get("correo"));
        }
        if (r.equals("reloj")) {
            if (m.equals("POST")) {
                uid(ex);
                LocalDateTime antes = ahora();
                if ("true".equals(b.get("reset"))) offset = Duration.ZERO;
                else if (b.containsKey("avanzarMs")) offset = offset.plusMillis(Long.parseLong(b.get("avanzarMs")));
                else if (b.containsKey("irA")) {
                    LocalDateTime t = LocalDateTime.parse(b.get("irA").length() == 16 ? b.get("irA") + ":00" : b.get("irA"));
                    if (!t.isAfter(antes)) throw new Err(400, "Elige una fecha y hora posteriores a la actual.");
                    offset = offset.plus(Duration.between(antes, t));
                }
                expirar();
            }
            return mapa("ahora", F.format(ahora()), "offsetMs", offset.toMillis());
        }
        int uid = uid(ex);
        if (r.equals("yo")) return q("SELECT nombre,correo FROM paciente WHERE id=?", uid).get(0);
        if (r.equals("doctores") && p.length == 3 && m.equals("GET")) {
            String id = p[1];
            if (p[2].equals("fechas")) {
                List<String> out = new ArrayList<>();
                LocalDate hoy = ahora().toLocalDate();
                for (int i = 0; i < 100 && out.size() < 12; i++) {
                    LocalDate f = hoy.plusDays(i);
                    for (LocalDateTime h : franjas(id, f)) if (validar(uid, id, h) == null) { out.add(f.toString()); break; }
                }
                return mapa("fechas", out);
            }
            if (p[2].equals("horarios")) {
                String qs = ex.getRequestURI().getQuery() == null ? "" : ex.getRequestURI().getQuery();
                LocalDate f = LocalDate.parse(qs.replace("fecha=", ""));
                List<String> out = new ArrayList<>();
                for (LocalDateTime h : franjas(id, f)) if (validar(uid, id, h) == null) out.add(F.format(h));
                return mapa("horarios", out);
            }
        }
        if (r.equals("citas")) {
            if (p.length == 1 && m.equals("GET")) {
                List<Map<String, Object>> l = new ArrayList<>();
                for (var c : q(SEL_CITA + "WHERE c.paciente_id=? ORDER BY c.creada DESC, c.folio DESC", uid)) l.add(forma(c));
                return mapa("citas", l);
            }
            if (p.length == 1 && m.equals("POST")) return agendar(uid, b);
            if (p.length == 3) return accion(uid, p[1], p[2], m, b);
        }
        throw new Err(404, "Ruta no encontrada.");
    }

    static Object agendar(int uid, Map<String, String> b) {
        String doc = b.getOrDefault("doctorId", ""), ini = b.getOrDefault("inicio", "").replace('T', ' ');
        if (ini.length() == 16) ini += ":00";
        LocalDateTime inicio;
        try {
            inicio = LocalDateTime.parse(ini, F);
        } catch (Exception e) {
            throw new Err(400, "La fecha y hora no son válidas.");
        }
        String motivo = validar(uid, doc, inicio);
        if (motivo != null) throw new Err(409, motivo);
        LocalDateTime ya = ahora();
        var d = q("SELECT e.costo FROM doctor d JOIN especialidad e ON e.id=d.especialidad_id WHERE d.id=?", doc).get(0);
        var co = q("SELECT id FROM consultorio WHERE activo=1 AND id NOT IN (SELECT consultorio_id FROM cita WHERE inicio=? AND estatus IN " + ACT + ") ORDER BY id LIMIT 1", F.format(inicio));
        if (co.isEmpty()) throw new Err(409, "No hay consultorio libre en ese horario.");
        int n = ((Number) q("SELECT COALESCE(MAX(CAST(SUBSTR(folio,5) AS INTEGER)),0)+1 AS n FROM cita").get(0).get("n")).intValue();
        String folio = String.format("CIT-%06d", n), base = String.format("%08d", n);
        int suma = 0;
        for (int i = 0; i < base.length(); i++) suma += (base.charAt(i) - '0') * (i % 2 == 0 ? 3 : 1);
        String linea = "LP" + base + ((10 - suma % 10) % 10);
        try {
            x("INSERT INTO cita(folio,paciente_id,doctor_id,consultorio_id,inicio,fin,creada,vence_pago,costo,linea_pago) VALUES (?,?,?,?,?,?,?,?,?,?)",
                    folio, uid, doc, co.get(0).get("id"), F.format(inicio), F.format(inicio.plusMinutes(30)), F.format(ya),
                    F.format(ya.plusHours(parInt("PLAZO_PAGO_HORAS"))), d.get("costo"), linea);
        } catch (DbErr e) {
            throw new Err(409, traducir(e.getMessage()));
        }
        log(s(q("SELECT nombre FROM paciente WHERE id=?", uid).get(0).get("nombre")), "AGENDAR", folio, "Cita " + F.format(inicio) + " con " + doc);
        return citaDe(uid, folio);
    }

    static Object accion(int uid, String folio, String que, String m, Map<String, String> b) {
        Map<String, Object> c = citaDe(uid, folio);
        String est = s(c.get("estatus"));
        boolean activa = est.equals("AGENDADA_PENDIENTE_PAGO") || est.equals("PAGADA_PENDIENTE_ATENDER");
        LocalDateTime ya = ahora();
        switch (que) {
            case "pago" -> {
                if (est.equals("CANCELADA_FALTA_PAGO")) throw new Err(409, "La cita ya se canceló por falta de pago; no se acepta el pago.");
                if (est.equals("PAGADA_PENDIENTE_ATENDER")) throw new Err(409, "La cita ya está pagada; no se genera un segundo pago.");
                if (!activa) throw new Err(409, "Esta cita ya no está pendiente de pago.");
                String metodo = b.getOrDefault("metodo", "").trim();
                if (metodo.isEmpty() || metodo.length() > 60) throw new Err(400, "Indica un método de pago válido.");
                int n = ((Number) q("SELECT COUNT(*)+1 AS n FROM pago").get(0).get("n")).intValue();
                try {
                    x("INSERT INTO pago(cita_folio,recibo,metodo,autorizacion,monto,fecha) VALUES (?,?,?,?,?,?)",
                            folio, String.format("REC-%06d", n), metodo, String.format("AUT-%06d", 100000 + n * 37), c.get("costo"), F.format(ya));
                } catch (DbErr e) {
                    throw new Err(409, traducir(e.getMessage()));
                }
                log("Paciente", "PAGO", folio, "Pago de " + c.get("costo") + " por " + metodo);
                return citaDe(uid, folio);
            }
            case "cancelacion", "cancelar", "clinica" -> {
                if (!activa) throw new Err(409, "La cita no se puede cancelar porque está en estatus «" + est + "».");
                if (que.equals("cancelacion")) return reembolso(c);
                boolean pagada = est.equals("PAGADA_PENDIENTE_ATENDER");
                if (que.equals("cancelar")) {
                    if (!ya.isBefore(LocalDateTime.parse(s(c.get("inicio")), F))) throw new Err(409, "La cita ya inició; ya no puede cancelarse.");
                    var r = reembolso(c);
                    x("UPDATE cita SET estatus='CANCELADA_PACIENTE' WHERE folio=?", folio);
                    if (pagada) x("INSERT INTO reembolso(cita_folio,porcentaje,monto,politica,origen,fecha) VALUES (?,?,?,?,'PACIENTE',?)",
                            folio, r.get("porcentaje"), r.get("monto"), r.get("politica"), F.format(ya));
                    log("Paciente", "CANCELAR_PACIENTE", folio, r.get("politica") + "; " + r.get("porcentaje") + " %");
                } else {
                    x("UPDATE cita SET estatus='CANCELADA_CLINICA' WHERE folio=?", folio);
                    if (pagada) x("INSERT INTO reembolso(cita_folio,porcentaje,monto,politica,origen,fecha) VALUES (?,100,?,?,'CLINICA',?)",
                            folio, c.get("costo"), "Cancelación de la clínica: reembolso completo", F.format(ya));
                    log("Recepción", "CANCELAR_CLINICA", folio, "Cancelación de la clínica (demostración); reembolso 100 %");
                }
                return citaDe(uid, folio);
            }
            default -> throw new Err(404, "Ruta no encontrada.");
        }
    }

    static void enviar(HttpExchange ex, int code, String tipo, byte[] datos) throws IOException {
        ex.getResponseHeaders().set("Content-Type", tipo);
        ex.getResponseHeaders().set("Cache-Control", "no-store");
        ex.sendResponseHeaders(code, datos.length);
        try (var o = ex.getResponseBody()) {
            o.write(datos);
        }
    }

    public static void main(String[] args) throws Exception {
        String db = args.length > 0 ? args[0] : "lindavista.db";
        int puerto = args.length > 1 ? Integer.parseInt(args[1]) : 7070;
        if (!Files.exists(Path.of(db))) {
            System.out.println("No se encontró la base " + db + ". Crea una con: sqlite3 lindavista.db < lindavista_sqlite.sql");
            return;
        }
        cn = DriverManager.getConnection("jdbc:sqlite:" + db);
        cn.createStatement().execute("PRAGMA foreign_keys=ON");
        for (var r : q("SELECT clave,valor FROM parametro")) par.put(s(r.get("clave")), s(r.get("valor")));
        for (var r : q("SELECT fecha FROM feriado")) feriados.add(s(r.get("fecha")));
        HttpServer srv = HttpServer.create(new InetSocketAddress(puerto), 0);
        srv.setExecutor(Executors.newFixedThreadPool(8));
        srv.createContext("/", ex -> {
            try {
                ruta(ex);
            } catch (Err e) {
                enviar(ex, e.code, "application/json; charset=utf-8", j(mapa("error", e.getMessage())).getBytes(StandardCharsets.UTF_8));
            } catch (Exception e) {
                e.printStackTrace();
                enviar(ex, 500, "application/json; charset=utf-8", j(mapa("error", "Error interno del servidor.")).getBytes(StandardCharsets.UTF_8));
            }
        });
        srv.start();
        String url = "http://localhost:" + puerto;
        System.out.println("Servidor de citas en marcha: " + url + "  (Ctrl+C para detenerlo)");
        try {
            if (java.awt.Desktop.isDesktopSupported() && java.awt.Desktop.getDesktop().isSupported(java.awt.Desktop.Action.BROWSE))
                java.awt.Desktop.getDesktop().browse(new java.net.URI(url));
        } catch (Throwable ignorada) {
            // sin navegador disponible: abre la dirección a mano
        }
    }
}
