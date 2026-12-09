-- Clínica Lindavista · base de datos (SQLite 3.35+)  ·  se crea completa con este script (RNF-45)
-- Uso:  sqlite3 lindavista.db < lindavista_sqlite.sql
PRAGMA foreign_keys = ON;

CREATE TABLE especialidad(
  id INTEGER PRIMARY KEY, nombre TEXT NOT NULL UNIQUE,
  costo NUMERIC NOT NULL CHECK(costo>0),
  duracion_min INTEGER NOT NULL DEFAULT 30 CHECK(duracion_min=30),
  icono TEXT);
CREATE TABLE turno(
  codigo TEXT PRIMARY KEY CHECK(codigo IN ('M','V')), nombre TEXT NOT NULL,
  hora_inicio TEXT NOT NULL, hora_fin TEXT NOT NULL, CHECK(hora_inicio<hora_fin));
CREATE TABLE doctor(
  id TEXT PRIMARY KEY, nombre TEXT NOT NULL, cedula TEXT NOT NULL UNIQUE,
  especialidad_id INTEGER NOT NULL REFERENCES especialidad(id),
  turno TEXT NOT NULL REFERENCES turno(codigo),
  activo INTEGER NOT NULL DEFAULT 1 CHECK(activo IN (0,1)));
-- Un doctor trabaja un solo turno por día: la llave primaria impide dos bloques el mismo día.
CREATE TABLE doctor_dia(
  doctor_id TEXT NOT NULL REFERENCES doctor(id) ON DELETE CASCADE,
  dia_semana INTEGER NOT NULL CHECK(dia_semana BETWEEN 1 AND 7),   -- 1=lunes ... 7=domingo
  PRIMARY KEY(doctor_id,dia_semana));
CREATE TABLE consultorio(
  id TEXT PRIMARY KEY, edificio TEXT NOT NULL, piso INTEGER NOT NULL,
  sucursal TEXT NOT NULL DEFAULT 'Lindavista', activo INTEGER NOT NULL DEFAULT 1 CHECK(activo IN (0,1)));
CREATE TABLE feriado(fecha TEXT PRIMARY KEY, nombre TEXT NOT NULL);
CREATE TABLE parametro(clave TEXT PRIMARY KEY, valor TEXT NOT NULL, descripcion TEXT);
CREATE TABLE paciente(
  id INTEGER PRIMARY KEY AUTOINCREMENT, nombre TEXT NOT NULL,
  correo TEXT NOT NULL UNIQUE COLLATE NOCASE,
  salt TEXT NOT NULL, contrasena_hash TEXT NOT NULL,            -- nunca la contraseña en claro
  creado TEXT NOT NULL DEFAULT (datetime('now')));
CREATE TABLE cita(
  folio TEXT PRIMARY KEY,
  paciente_id INTEGER NOT NULL REFERENCES paciente(id),
  doctor_id TEXT NOT NULL REFERENCES doctor(id),
  consultorio_id TEXT NOT NULL REFERENCES consultorio(id),
  inicio TEXT NOT NULL, fin TEXT NOT NULL, creada TEXT NOT NULL, vence_pago TEXT NOT NULL,   -- 'AAAA-MM-DD HH:MM:SS'
  costo NUMERIC NOT NULL CHECK(costo>0),
  linea_pago TEXT NOT NULL UNIQUE,
  estatus TEXT NOT NULL DEFAULT 'AGENDADA_PENDIENTE_PAGO' CHECK(estatus IN ('AGENDADA_PENDIENTE_PAGO','PAGADA_PENDIENTE_ATENDER','CANCELADA_FALTA_PAGO','CANCELADA_PACIENTE','CANCELADA_CLINICA','ATENDIDA','NO_ACUDIO')),
  CHECK(strftime('%M',inicio) IN ('00','30') AND strftime('%S',inicio)='00'),
  CHECK(fin=datetime(inicio,'+30 minutes')));
-- Ningún doctor, consultorio o paciente puede tener dos citas activas a la misma hora (físicamente imposible).
CREATE UNIQUE INDEX ux_cita_doctor      ON cita(doctor_id,inicio)      WHERE estatus IN ('AGENDADA_PENDIENTE_PAGO','PAGADA_PENDIENTE_ATENDER');
CREATE UNIQUE INDEX ux_cita_consultorio ON cita(consultorio_id,inicio) WHERE estatus IN ('AGENDADA_PENDIENTE_PAGO','PAGADA_PENDIENTE_ATENDER');
CREATE UNIQUE INDEX ux_cita_paciente    ON cita(paciente_id,inicio)    WHERE estatus IN ('AGENDADA_PENDIENTE_PAGO','PAGADA_PENDIENTE_ATENDER');
CREATE UNIQUE INDEX ux_cita_pac_doctor  ON cita(paciente_id,doctor_id) WHERE estatus IN ('AGENDADA_PENDIENTE_PAGO','PAGADA_PENDIENTE_ATENDER');  -- RN-05
CREATE INDEX ix_cita_inicio ON cita(inicio);
CREATE TABLE pago(
  id INTEGER PRIMARY KEY AUTOINCREMENT, cita_folio TEXT NOT NULL UNIQUE REFERENCES cita(folio),   -- un solo pago por cita
  recibo TEXT NOT NULL UNIQUE, metodo TEXT NOT NULL, autorizacion TEXT,
  monto NUMERIC NOT NULL CHECK(monto>0), fecha TEXT NOT NULL);
CREATE TABLE reembolso(
  id INTEGER PRIMARY KEY AUTOINCREMENT, cita_folio TEXT NOT NULL UNIQUE REFERENCES cita(folio),
  porcentaje INTEGER NOT NULL CHECK(porcentaje IN (0,50,100)), monto NUMERIC NOT NULL CHECK(monto>=0),
  politica TEXT NOT NULL, origen TEXT NOT NULL CHECK(origen IN ('PACIENTE','CLINICA')), fecha TEXT NOT NULL);
CREATE TABLE bitacora(
  id INTEGER PRIMARY KEY AUTOINCREMENT, fecha TEXT NOT NULL, actor TEXT NOT NULL,
  evento TEXT NOT NULL, folio TEXT, detalle TEXT);

-- Reglas que la propia base hace cumplir ------------------------------------------------------
CREATE TRIGGER trg_cita_jornada BEFORE INSERT ON cita
WHEN NOT EXISTS (SELECT 1 FROM doctor d JOIN turno t ON t.codigo=d.turno JOIN doctor_dia dd ON dd.doctor_id=d.id
  WHERE d.id=NEW.doctor_id AND d.activo=1
    AND dd.dia_semana=(CASE strftime('%w',NEW.inicio) WHEN '0' THEN 7 ELSE CAST(strftime('%w',NEW.inicio) AS INTEGER) END)
    AND substr(time(NEW.inicio),1,5)>=t.hora_inicio AND substr(time(NEW.fin),1,5)<=t.hora_fin)
BEGIN SELECT RAISE(ABORT,'El horario está fuera de la jornada del doctor'); END;
CREATE TRIGGER trg_cita_costo BEFORE INSERT ON cita
WHEN NEW.costo <> (SELECT e.costo FROM doctor d JOIN especialidad e ON e.id=d.especialidad_id WHERE d.id=NEW.doctor_id)
BEGIN SELECT RAISE(ABORT,'El costo no coincide con la especialidad del doctor'); END;
CREATE TRIGGER trg_pago_valido BEFORE INSERT ON pago
WHEN (SELECT estatus FROM cita WHERE folio=NEW.cita_folio) IS NOT 'AGENDADA_PENDIENTE_PAGO'
BEGIN SELECT RAISE(ABORT,'La cita no está pendiente de pago'); END;
CREATE TRIGGER trg_pago_plazo BEFORE INSERT ON pago
WHEN NEW.fecha > (SELECT vence_pago FROM cita WHERE folio=NEW.cita_folio)
BEGIN SELECT RAISE(ABORT,'El plazo de 8 horas para pagar ya venció'); END;
CREATE TRIGGER trg_pago_monto BEFORE INSERT ON pago
WHEN NEW.monto <> (SELECT costo FROM cita WHERE folio=NEW.cita_folio)
BEGIN SELECT RAISE(ABORT,'El monto no coincide con el costo de la cita'); END;
CREATE TRIGGER trg_pago_estatus AFTER INSERT ON pago
BEGIN UPDATE cita SET estatus='PAGADA_PENDIENTE_ATENDER' WHERE folio=NEW.cita_folio; END;
CREATE TRIGGER trg_bitacora_no_update BEFORE UPDATE ON bitacora BEGIN SELECT RAISE(ABORT,'La bitácora es de solo inserción'); END;
CREATE TRIGGER trg_bitacora_no_delete BEFORE DELETE ON bitacora BEGIN SELECT RAISE(ABORT,'La bitácora es de solo inserción'); END;

CREATE VIEW v_doctor AS
SELECT d.id, d.nombre, e.nombre AS especialidad, e.costo, t.nombre AS turno, t.hora_inicio, t.hora_fin,
       (SELECT group_concat(dia_semana) FROM (SELECT dia_semana FROM doctor_dia WHERE doctor_id=d.id ORDER BY dia_semana)) AS dias, d.activo
FROM doctor d JOIN especialidad e ON e.id=d.especialidad_id JOIN turno t ON t.codigo=d.turno;
CREATE VIEW v_cita_detalle AS
SELECT c.folio, p.nombre AS paciente, p.correo, d.nombre AS doctor, e.nombre AS especialidad, c.inicio, c.fin,
       c.consultorio_id, co.edificio, co.piso, c.costo, c.linea_pago, c.vence_pago, c.estatus
FROM cita c JOIN paciente p ON p.id=c.paciente_id JOIN doctor d ON d.id=c.doctor_id
JOIN especialidad e ON e.id=d.especialidad_id JOIN consultorio co ON co.id=c.consultorio_id;

-- Catálogo (datos de arranque) ------------------------------------------------------------------
INSERT INTO especialidad(id,nombre,costo,icono) VALUES (1,'Cardiología',800,'❤️');
INSERT INTO especialidad(id,nombre,costo,icono) VALUES (2,'Pediatría',600,'🧸');
INSERT INTO especialidad(id,nombre,costo,icono) VALUES (3,'Dermatología',700,'🧴');
INSERT INTO especialidad(id,nombre,costo,icono) VALUES (4,'Ginecología',850,'🌸');
INSERT INTO especialidad(id,nombre,costo,icono) VALUES (5,'Traumatología',900,'🦴');
INSERT INTO especialidad(id,nombre,costo,icono) VALUES (6,'Oftalmología',750,'👁️');
INSERT INTO especialidad(id,nombre,costo,icono) VALUES (7,'Neurología',1000,'🧠');
INSERT INTO especialidad(id,nombre,costo,icono) VALUES (8,'Otorrinolaringología',780,'👂');
INSERT INTO especialidad(id,nombre,costo,icono) VALUES (9,'Nutrición',500,'🥗');
INSERT INTO turno(codigo,nombre,hora_inicio,hora_fin) VALUES ('M','Matutino','08:00','14:00');
INSERT INTO turno(codigo,nombre,hora_inicio,hora_fin) VALUES ('V','Vespertino','15:00','20:00');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('D1','Dr. Roberto Salinas','CED-1001',1,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('D2','Dra. Laura Mendoza','CED-1002',1,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E01','Dra. Beatriz Herrera','CED-1003',1,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E02','Dr. Carlos Olvera','CED-1004',1,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E03','Dra. Daniela Garza','CED-1005',1,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('D3','Dra. Elena Ruiz','CED-1006',2,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E04','Dr. Eduardo Navarro','CED-1007',2,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E05','Dra. Fernanda Fuentes','CED-1008',2,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E06','Dr. Gabriel Medina','CED-1009',2,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E07','Dra. Helena Escobar','CED-1010',2,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('D4','Dr. Marcos Ortega','CED-1011',3,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E08','Dr. Ignacio Lozano','CED-1012',3,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E09','Dra. Jimena Domínguez','CED-1013',3,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E10','Dr. Luis Kuri','CED-1014',3,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E11','Dra. Mariana Castillo','CED-1015',3,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E12','Dr. Nicolás Juárez','CED-1016',4,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E13','Dra. Paola Barrera','CED-1017',4,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E14','Dr. Ricardo Ibarra','CED-1018',4,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E15','Dr. Andrés Barrera','CED-1019',4,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E16','Dra. Beatriz Ibarra','CED-1020',4,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E17','Dr. Carlos Aguilar','CED-1021',5,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E18','Dra. Daniela Herrera','CED-1022',5,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E19','Dr. Eduardo Olvera','CED-1023',5,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E20','Dra. Fernanda Garza','CED-1024',5,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E21','Dr. Gabriel Navarro','CED-1025',5,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E22','Dra. Helena Fuentes','CED-1026',6,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E23','Dr. Ignacio Medina','CED-1027',6,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E24','Dra. Jimena Escobar','CED-1028',6,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E25','Dr. Luis Lozano','CED-1029',6,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E26','Dra. Mariana Domínguez','CED-1030',6,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E27','Dr. Nicolás Kuri','CED-1031',7,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E28','Dra. Paola Castillo','CED-1032',7,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E29','Dr. Ricardo Juárez','CED-1033',7,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E30','Dr. Andrés Castillo','CED-1034',7,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E31','Dra. Beatriz Juárez','CED-1035',7,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E32','Dr. Carlos Barrera','CED-1036',8,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E33','Dra. Daniela Ibarra','CED-1037',8,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E34','Dr. Eduardo Aguilar','CED-1038',8,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E35','Dra. Fernanda Herrera','CED-1039',8,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E36','Dr. Gabriel Olvera','CED-1040',8,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E37','Dra. Helena Garza','CED-1041',9,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E38','Dr. Ignacio Navarro','CED-1042',9,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E39','Dra. Jimena Fuentes','CED-1043',9,'M');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E40','Dr. Luis Medina','CED-1044',9,'V');
INSERT INTO doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E41','Dra. Mariana Escobar','CED-1045',9,'M');
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D1',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D1',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D1',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D1',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D1',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D2',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D2',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D2',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D2',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D2',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E01',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E01',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E01',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E02',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E02',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E02',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E03',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E03',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E03',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D3',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D3',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D3',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D3',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D3',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E04',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E04',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E04',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E04',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E04',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E05',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E05',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E05',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E06',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E06',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E06',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E07',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E07',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E07',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D4',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D4',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D4',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D4',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('D4',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E08',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E08',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E08',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E08',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E08',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E09',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E09',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E09',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E10',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E10',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E10',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E11',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E11',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E11',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E12',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E12',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E12',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E12',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E12',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E13',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E13',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E13',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E13',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E13',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E14',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E14',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E14',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E15',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E15',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E15',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E16',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E16',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E16',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E17',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E17',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E17',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E17',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E17',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E18',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E18',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E18',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E18',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E18',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E19',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E19',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E19',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E20',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E20',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E20',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E21',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E21',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E21',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E22',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E22',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E22',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E22',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E22',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E23',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E23',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E23',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E23',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E23',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E24',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E24',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E24',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E25',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E25',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E25',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E26',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E26',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E26',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E27',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E27',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E27',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E27',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E27',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E28',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E28',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E28',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E28',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E28',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E29',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E29',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E29',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E30',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E30',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E30',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E31',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E31',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E31',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E32',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E32',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E32',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E32',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E32',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E33',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E33',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E33',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E33',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E33',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E34',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E34',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E34',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E35',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E35',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E35',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E36',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E36',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E36',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E37',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E37',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E37',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E37',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E37',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E38',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E38',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E38',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E38',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E38',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E39',1);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E39',3);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E39',5);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E40',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E40',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E40',6);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E41',2);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E41',4);
INSERT INTO doctor_dia(doctor_id,dia_semana) VALUES ('E41',6);
INSERT INTO consultorio(id,edificio,piso) VALUES ('C-101','A',1);
INSERT INTO consultorio(id,edificio,piso) VALUES ('C-102','A',1);
INSERT INTO consultorio(id,edificio,piso) VALUES ('C-103','A',1);
INSERT INTO consultorio(id,edificio,piso) VALUES ('C-104','A',1);
INSERT INTO consultorio(id,edificio,piso) VALUES ('C-105','A',1);
INSERT INTO consultorio(id,edificio,piso) VALUES ('C-201','A',2);
INSERT INTO consultorio(id,edificio,piso) VALUES ('C-202','A',2);
INSERT INTO consultorio(id,edificio,piso) VALUES ('C-203','A',2);
INSERT INTO consultorio(id,edificio,piso) VALUES ('C-204','A',2);
INSERT INTO consultorio(id,edificio,piso) VALUES ('C-205','A',2);
INSERT INTO consultorio(id,edificio,piso) VALUES ('C-301','A',3);
INSERT INTO consultorio(id,edificio,piso) VALUES ('C-302','A',3);
INSERT INTO consultorio(id,edificio,piso) VALUES ('C-303','A',3);
INSERT INTO consultorio(id,edificio,piso) VALUES ('C-304','A',3);
INSERT INTO consultorio(id,edificio,piso) VALUES ('C-305','A',3);
INSERT INTO consultorio(id,edificio,piso) VALUES ('B-101','B',1);
INSERT INTO consultorio(id,edificio,piso) VALUES ('B-102','B',1);
INSERT INTO consultorio(id,edificio,piso) VALUES ('B-103','B',1);
INSERT INTO consultorio(id,edificio,piso) VALUES ('B-104','B',1);
INSERT INTO consultorio(id,edificio,piso) VALUES ('B-105','B',1);
INSERT INTO consultorio(id,edificio,piso) VALUES ('B-201','B',2);
INSERT INTO consultorio(id,edificio,piso) VALUES ('B-202','B',2);
INSERT INTO consultorio(id,edificio,piso) VALUES ('B-203','B',2);
INSERT INTO consultorio(id,edificio,piso) VALUES ('B-204','B',2);
INSERT INTO consultorio(id,edificio,piso) VALUES ('B-205','B',2);
INSERT INTO consultorio(id,edificio,piso) VALUES ('B-301','B',3);
INSERT INTO consultorio(id,edificio,piso) VALUES ('B-302','B',3);
INSERT INTO consultorio(id,edificio,piso) VALUES ('B-303','B',3);
INSERT INTO consultorio(id,edificio,piso) VALUES ('B-304','B',3);
INSERT INTO consultorio(id,edificio,piso) VALUES ('B-305','B',3);
INSERT INTO feriado(fecha,nombre) VALUES ('2026-11-16','Día de la Revolución (observado)');
INSERT INTO feriado(fecha,nombre) VALUES ('2026-12-25','Navidad');
INSERT INTO feriado(fecha,nombre) VALUES ('2027-01-01','Año Nuevo');
INSERT INTO parametro(clave,valor,descripcion) VALUES ('PLAZO_PAGO_HORAS','8','Horas para pagar una cita antes de cancelarse automáticamente');
INSERT INTO parametro(clave,valor,descripcion) VALUES ('ANTICIPACION_MIN_HORAS','48','Anticipación mínima para agendar (2 días)');
INSERT INTO parametro(clave,valor,descripcion) VALUES ('ANTICIPACION_MAX_MESES','3','Anticipación máxima para agendar');
INSERT INTO parametro(clave,valor,descripcion) VALUES ('DIAS_HABILES_REEMBOLSO_100','3','Días hábiles o más: reembolso 100 %');
INSERT INTO parametro(clave,valor,descripcion) VALUES ('DIAS_HABILES_REEMBOLSO_50','2','Días hábiles exactos: reembolso 50 %');
INSERT INTO parametro(clave,valor,descripcion) VALUES ('DURACION_CONSULTA_MIN','30','Duración de cada cita en minutos');

-- ===== CONSULTAS LISTAS PARA USAR (parámetros con nombre :doctor, :fecha, :ahora) ================
-- Horarios libres de un doctor en una fecha (respeta ventana 48 h–3 meses, jornada, doctor y consultorio libres):
-- WITH RECURSIVE franja(inicio) AS (
--   SELECT datetime(:fecha||' '||t.hora_inicio) FROM doctor d JOIN turno t ON t.codigo=d.turno JOIN doctor_dia dd ON dd.doctor_id=d.id
--    WHERE d.id=:doctor AND d.activo=1 AND dd.dia_semana=(CASE strftime('%w',:fecha) WHEN '0' THEN 7 ELSE CAST(strftime('%w',:fecha) AS INTEGER) END)
--   UNION ALL
--   SELECT datetime(inicio,'+30 minutes') FROM franja, doctor d JOIN turno t ON t.codigo=d.turno
--    WHERE d.id=:doctor AND datetime(inicio,'+60 minutes')<=datetime(:fecha||' '||t.hora_fin))
-- SELECT inicio FROM franja f
--  WHERE inicio>=datetime(:ahora,'+48 hours') AND inicio<=datetime(:ahora,'+3 months')
--    AND NOT EXISTS(SELECT 1 FROM cita c WHERE c.doctor_id=:doctor AND c.inicio=f.inicio AND c.estatus IN ('AGENDADA_PENDIENTE_PAGO','PAGADA_PENDIENTE_ATENDER'))
--    AND (SELECT COUNT(*) FROM cita c WHERE c.inicio=f.inicio AND c.estatus IN ('AGENDADA_PENDIENTE_PAGO','PAGADA_PENDIENTE_ATENDER')) < (SELECT COUNT(*) FROM consultorio WHERE activo=1)
--  ORDER BY inicio;
-- Cancelar automáticamente las citas sin pago pasadas las 8 h:
-- UPDATE cita SET estatus='CANCELADA_FALTA_PAGO' WHERE estatus='AGENDADA_PENDIENTE_PAGO' AND vence_pago < :ahora;
