-- Clínica Lindavista · base de datos para Microsoft SQL Server 2022 Express (RNF-44)  ·  script completo (RNF-45)
-- Ejecutar en SSMS o con sqlcmd.  NOTA: esta versión T-SQL no se pudo ejecutar en el entorno donde se generó; revísala con un doctor de BD.
IF DB_ID(N'Lindavista') IS NULL CREATE DATABASE Lindavista;
GO
USE Lindavista;
GO
CREATE TABLE dbo.especialidad(id INT NOT NULL PRIMARY KEY, nombre NVARCHAR(60) NOT NULL UNIQUE,
  costo DECIMAL(10,2) NOT NULL CHECK(costo>0), duracion_min TINYINT NOT NULL DEFAULT 30 CHECK(duracion_min=30), icono NVARCHAR(8) NULL);
CREATE TABLE dbo.turno(codigo CHAR(1) NOT NULL PRIMARY KEY CHECK(codigo IN ('M','V')), nombre NVARCHAR(20) NOT NULL,
  hora_inicio TIME(0) NOT NULL, hora_fin TIME(0) NOT NULL, CHECK(hora_inicio<hora_fin));
CREATE TABLE dbo.doctor(id VARCHAR(8) NOT NULL PRIMARY KEY, nombre NVARCHAR(80) NOT NULL, cedula VARCHAR(20) NOT NULL UNIQUE,
  especialidad_id INT NOT NULL REFERENCES dbo.especialidad(id), turno CHAR(1) NOT NULL REFERENCES dbo.turno(codigo), activo BIT NOT NULL DEFAULT 1);
CREATE TABLE dbo.doctor_dia(doctor_id VARCHAR(8) NOT NULL REFERENCES dbo.doctor(id) ON DELETE CASCADE,
  dia_semana TINYINT NOT NULL CHECK(dia_semana BETWEEN 1 AND 7), PRIMARY KEY(doctor_id,dia_semana));   -- 1=lunes ... 7=domingo
CREATE TABLE dbo.consultorio(id VARCHAR(8) NOT NULL PRIMARY KEY, edificio CHAR(1) NOT NULL, piso TINYINT NOT NULL,
  sucursal NVARCHAR(40) NOT NULL DEFAULT N'Lindavista', activo BIT NOT NULL DEFAULT 1);
CREATE TABLE dbo.feriado(fecha DATE NOT NULL PRIMARY KEY, nombre NVARCHAR(80) NOT NULL);
CREATE TABLE dbo.parametro(clave VARCHAR(40) NOT NULL PRIMARY KEY, valor NVARCHAR(40) NOT NULL, descripcion NVARCHAR(200) NULL);
CREATE TABLE dbo.paciente(id INT IDENTITY(1,1) PRIMARY KEY, nombre NVARCHAR(80) NOT NULL, correo NVARCHAR(120) NOT NULL UNIQUE,
  salt VARCHAR(64) NOT NULL, contrasena_hash VARCHAR(128) NOT NULL, creado DATETIME2(0) NOT NULL DEFAULT SYSDATETIME());
CREATE TABLE dbo.cita(folio VARCHAR(12) NOT NULL PRIMARY KEY,
  paciente_id INT NOT NULL REFERENCES dbo.paciente(id), doctor_id VARCHAR(8) NOT NULL REFERENCES dbo.doctor(id),
  consultorio_id VARCHAR(8) NOT NULL REFERENCES dbo.consultorio(id),
  inicio DATETIME2(0) NOT NULL, fin DATETIME2(0) NOT NULL, creada DATETIME2(0) NOT NULL, vence_pago DATETIME2(0) NOT NULL,
  costo DECIMAL(10,2) NOT NULL CHECK(costo>0), linea_pago VARCHAR(16) NOT NULL UNIQUE,
  estatus VARCHAR(30) NOT NULL DEFAULT 'AGENDADA_PENDIENTE_PAGO' CHECK(estatus IN ('AGENDADA_PENDIENTE_PAGO','PAGADA_PENDIENTE_ATENDER','CANCELADA_FALTA_PAGO','CANCELADA_PACIENTE','CANCELADA_CLINICA','ATENDIDA','NO_ACUDIO')),
  CONSTRAINT ck_cita_media_hora CHECK(DATEPART(MINUTE,inicio) IN (0,30) AND DATEPART(SECOND,inicio)=0),
  CONSTRAINT ck_cita_fin CHECK(fin=DATEADD(MINUTE,30,inicio)));
CREATE UNIQUE INDEX ux_cita_doctor      ON dbo.cita(doctor_id,inicio)      WHERE estatus IN ('AGENDADA_PENDIENTE_PAGO','PAGADA_PENDIENTE_ATENDER');
CREATE UNIQUE INDEX ux_cita_consultorio ON dbo.cita(consultorio_id,inicio) WHERE estatus IN ('AGENDADA_PENDIENTE_PAGO','PAGADA_PENDIENTE_ATENDER');
CREATE UNIQUE INDEX ux_cita_paciente    ON dbo.cita(paciente_id,inicio)    WHERE estatus IN ('AGENDADA_PENDIENTE_PAGO','PAGADA_PENDIENTE_ATENDER');
CREATE UNIQUE INDEX ux_cita_pac_doctor  ON dbo.cita(paciente_id,doctor_id) WHERE estatus IN ('AGENDADA_PENDIENTE_PAGO','PAGADA_PENDIENTE_ATENDER');
CREATE INDEX ix_cita_inicio ON dbo.cita(inicio);
CREATE TABLE dbo.pago(id INT IDENTITY(1,1) PRIMARY KEY, cita_folio VARCHAR(12) NOT NULL UNIQUE REFERENCES dbo.cita(folio),
  recibo VARCHAR(16) NOT NULL UNIQUE, metodo NVARCHAR(60) NOT NULL, autorizacion VARCHAR(20) NULL,
  monto DECIMAL(10,2) NOT NULL CHECK(monto>0), fecha DATETIME2(0) NOT NULL);
CREATE TABLE dbo.reembolso(id INT IDENTITY(1,1) PRIMARY KEY, cita_folio VARCHAR(12) NOT NULL UNIQUE REFERENCES dbo.cita(folio),
  porcentaje TINYINT NOT NULL CHECK(porcentaje IN (0,50,100)), monto DECIMAL(10,2) NOT NULL CHECK(monto>=0),
  politica NVARCHAR(120) NOT NULL, origen VARCHAR(10) NOT NULL CHECK(origen IN ('PACIENTE','CLINICA')), fecha DATETIME2(0) NOT NULL);
CREATE TABLE dbo.bitacora(id INT IDENTITY(1,1) PRIMARY KEY, fecha DATETIME2(0) NOT NULL, actor NVARCHAR(80) NOT NULL,
  evento VARCHAR(40) NOT NULL, folio VARCHAR(12) NULL, detalle NVARCHAR(400) NULL);
GO
CREATE TRIGGER dbo.trg_cita_valida ON dbo.cita AFTER INSERT AS
BEGIN
  IF EXISTS(SELECT 1 FROM inserted i WHERE NOT EXISTS(SELECT 1 FROM dbo.doctor d JOIN dbo.turno t ON t.codigo=d.turno
       JOIN dbo.doctor_dia dd ON dd.doctor_id=d.id
       WHERE d.id=i.doctor_id AND d.activo=1 AND dd.dia_semana=((DATEPART(WEEKDAY,i.inicio)+@@DATEFIRST-2)%7)+1
         AND CAST(i.inicio AS TIME)>=t.hora_inicio AND CAST(i.fin AS TIME)<=t.hora_fin))
  BEGIN ROLLBACK TRANSACTION; THROW 50001,N'El horario está fuera de la jornada del doctor.',1; END
  IF EXISTS(SELECT 1 FROM inserted i JOIN dbo.doctor d ON d.id=i.doctor_id JOIN dbo.especialidad e ON e.id=d.especialidad_id WHERE i.costo<>e.costo)
  BEGIN ROLLBACK TRANSACTION; THROW 50002,N'El costo no coincide con la especialidad del doctor.',1; END
END
GO
CREATE TRIGGER dbo.trg_pago_valida ON dbo.pago AFTER INSERT AS
BEGIN
  IF EXISTS(SELECT 1 FROM inserted i JOIN dbo.cita c ON c.folio=i.cita_folio WHERE c.estatus<>'AGENDADA_PENDIENTE_PAGO')
  BEGIN ROLLBACK TRANSACTION; THROW 50003,N'La cita no está pendiente de pago.',1; END
  IF EXISTS(SELECT 1 FROM inserted i JOIN dbo.cita c ON c.folio=i.cita_folio WHERE i.fecha>c.vence_pago)
  BEGIN ROLLBACK TRANSACTION; THROW 50004,N'El plazo de 8 horas para pagar ya venció.',1; END
  IF EXISTS(SELECT 1 FROM inserted i JOIN dbo.cita c ON c.folio=i.cita_folio WHERE i.monto<>c.costo)
  BEGIN ROLLBACK TRANSACTION; THROW 50005,N'El monto no coincide con el costo de la cita.',1; END
  UPDATE c SET estatus='PAGADA_PENDIENTE_ATENDER' FROM dbo.cita c JOIN inserted i ON i.cita_folio=c.folio;
END
GO
CREATE TRIGGER dbo.trg_bitacora_solo_insercion ON dbo.bitacora INSTEAD OF UPDATE, DELETE AS
BEGIN THROW 50006,N'La bitácora es de solo inserción.',1; END
GO
CREATE VIEW dbo.v_doctor AS
SELECT d.id, d.nombre, e.nombre AS especialidad, e.costo, t.nombre AS turno, t.hora_inicio, t.hora_fin,
       (SELECT STRING_AGG(CAST(dia_semana AS VARCHAR(1)),',') WITHIN GROUP (ORDER BY dia_semana) FROM dbo.doctor_dia WHERE doctor_id=d.id) AS dias, d.activo
FROM dbo.doctor d JOIN dbo.especialidad e ON e.id=d.especialidad_id JOIN dbo.turno t ON t.codigo=d.turno;
GO
CREATE VIEW dbo.v_cita_detalle AS
SELECT c.folio, p.nombre AS paciente, p.correo, d.nombre AS doctor, e.nombre AS especialidad, c.inicio, c.fin,
       c.consultorio_id, co.edificio, co.piso, c.costo, c.linea_pago, c.vence_pago, c.estatus
FROM dbo.cita c JOIN dbo.paciente p ON p.id=c.paciente_id JOIN dbo.doctor d ON d.id=c.doctor_id
JOIN dbo.especialidad e ON e.id=d.especialidad_id JOIN dbo.consultorio co ON co.id=c.consultorio_id;
GO
-- Catálogo (datos de arranque)
INSERT INTO dbo.especialidad(id,nombre,costo,icono) VALUES (1,N'Cardiología',800,N'❤️');
INSERT INTO dbo.especialidad(id,nombre,costo,icono) VALUES (2,N'Pediatría',600,N'🧸');
INSERT INTO dbo.especialidad(id,nombre,costo,icono) VALUES (3,N'Dermatología',700,N'🧴');
INSERT INTO dbo.especialidad(id,nombre,costo,icono) VALUES (4,N'Ginecología',850,N'🌸');
INSERT INTO dbo.especialidad(id,nombre,costo,icono) VALUES (5,N'Traumatología',900,N'🦴');
INSERT INTO dbo.especialidad(id,nombre,costo,icono) VALUES (6,N'Oftalmología',750,N'👁️');
INSERT INTO dbo.especialidad(id,nombre,costo,icono) VALUES (7,N'Neurología',1000,N'🧠');
INSERT INTO dbo.especialidad(id,nombre,costo,icono) VALUES (8,N'Otorrinolaringología',780,N'👂');
INSERT INTO dbo.especialidad(id,nombre,costo,icono) VALUES (9,N'Nutrición',500,N'🥗');
INSERT INTO dbo.turno(codigo,nombre,hora_inicio,hora_fin) VALUES ('M',N'Matutino','08:00','14:00');
INSERT INTO dbo.turno(codigo,nombre,hora_inicio,hora_fin) VALUES ('V',N'Vespertino','15:00','20:00');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('D1',N'Dr. Roberto Salinas','CED-1001',1,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('D2',N'Dra. Laura Mendoza','CED-1002',1,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E01',N'Dra. Beatriz Herrera','CED-1003',1,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E02',N'Dr. Carlos Olvera','CED-1004',1,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E03',N'Dra. Daniela Garza','CED-1005',1,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('D3',N'Dra. Elena Ruiz','CED-1006',2,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E04',N'Dr. Eduardo Navarro','CED-1007',2,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E05',N'Dra. Fernanda Fuentes','CED-1008',2,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E06',N'Dr. Gabriel Medina','CED-1009',2,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E07',N'Dra. Helena Escobar','CED-1010',2,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('D4',N'Dr. Marcos Ortega','CED-1011',3,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E08',N'Dr. Ignacio Lozano','CED-1012',3,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E09',N'Dra. Jimena Domínguez','CED-1013',3,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E10',N'Dr. Luis Kuri','CED-1014',3,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E11',N'Dra. Mariana Castillo','CED-1015',3,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E12',N'Dr. Nicolás Juárez','CED-1016',4,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E13',N'Dra. Paola Barrera','CED-1017',4,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E14',N'Dr. Ricardo Ibarra','CED-1018',4,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E15',N'Dr. Andrés Barrera','CED-1019',4,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E16',N'Dra. Beatriz Ibarra','CED-1020',4,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E17',N'Dr. Carlos Aguilar','CED-1021',5,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E18',N'Dra. Daniela Herrera','CED-1022',5,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E19',N'Dr. Eduardo Olvera','CED-1023',5,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E20',N'Dra. Fernanda Garza','CED-1024',5,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E21',N'Dr. Gabriel Navarro','CED-1025',5,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E22',N'Dra. Helena Fuentes','CED-1026',6,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E23',N'Dr. Ignacio Medina','CED-1027',6,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E24',N'Dra. Jimena Escobar','CED-1028',6,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E25',N'Dr. Luis Lozano','CED-1029',6,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E26',N'Dra. Mariana Domínguez','CED-1030',6,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E27',N'Dr. Nicolás Kuri','CED-1031',7,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E28',N'Dra. Paola Castillo','CED-1032',7,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E29',N'Dr. Ricardo Juárez','CED-1033',7,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E30',N'Dr. Andrés Castillo','CED-1034',7,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E31',N'Dra. Beatriz Juárez','CED-1035',7,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E32',N'Dr. Carlos Barrera','CED-1036',8,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E33',N'Dra. Daniela Ibarra','CED-1037',8,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E34',N'Dr. Eduardo Aguilar','CED-1038',8,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E35',N'Dra. Fernanda Herrera','CED-1039',8,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E36',N'Dr. Gabriel Olvera','CED-1040',8,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E37',N'Dra. Helena Garza','CED-1041',9,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E38',N'Dr. Ignacio Navarro','CED-1042',9,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E39',N'Dra. Jimena Fuentes','CED-1043',9,'M');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E40',N'Dr. Luis Medina','CED-1044',9,'V');
INSERT INTO dbo.doctor(id,nombre,cedula,especialidad_id,turno) VALUES ('E41',N'Dra. Mariana Escobar','CED-1045',9,'M');
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D1',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D1',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D1',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D1',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D1',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D2',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D2',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D2',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D2',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D2',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E01',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E01',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E01',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E02',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E02',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E02',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E03',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E03',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E03',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D3',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D3',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D3',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D3',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D3',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E04',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E04',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E04',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E04',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E04',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E05',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E05',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E05',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E06',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E06',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E06',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E07',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E07',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E07',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D4',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D4',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D4',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D4',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('D4',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E08',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E08',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E08',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E08',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E08',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E09',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E09',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E09',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E10',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E10',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E10',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E11',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E11',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E11',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E12',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E12',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E12',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E12',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E12',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E13',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E13',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E13',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E13',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E13',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E14',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E14',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E14',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E15',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E15',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E15',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E16',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E16',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E16',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E17',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E17',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E17',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E17',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E17',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E18',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E18',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E18',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E18',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E18',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E19',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E19',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E19',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E20',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E20',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E20',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E21',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E21',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E21',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E22',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E22',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E22',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E22',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E22',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E23',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E23',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E23',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E23',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E23',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E24',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E24',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E24',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E25',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E25',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E25',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E26',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E26',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E26',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E27',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E27',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E27',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E27',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E27',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E28',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E28',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E28',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E28',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E28',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E29',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E29',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E29',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E30',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E30',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E30',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E31',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E31',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E31',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E32',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E32',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E32',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E32',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E32',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E33',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E33',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E33',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E33',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E33',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E34',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E34',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E34',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E35',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E35',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E35',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E36',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E36',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E36',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E37',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E37',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E37',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E37',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E37',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E38',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E38',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E38',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E38',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E38',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E39',1);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E39',3);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E39',5);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E40',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E40',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E40',6);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E41',2);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E41',4);
INSERT INTO dbo.doctor_dia(doctor_id,dia_semana) VALUES ('E41',6);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('C-101','A',1);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('C-102','A',1);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('C-103','A',1);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('C-104','A',1);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('C-105','A',1);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('C-201','A',2);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('C-202','A',2);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('C-203','A',2);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('C-204','A',2);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('C-205','A',2);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('C-301','A',3);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('C-302','A',3);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('C-303','A',3);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('C-304','A',3);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('C-305','A',3);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('B-101','B',1);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('B-102','B',1);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('B-103','B',1);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('B-104','B',1);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('B-105','B',1);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('B-201','B',2);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('B-202','B',2);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('B-203','B',2);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('B-204','B',2);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('B-205','B',2);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('B-301','B',3);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('B-302','B',3);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('B-303','B',3);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('B-304','B',3);
INSERT INTO dbo.consultorio(id,edificio,piso) VALUES ('B-305','B',3);
INSERT INTO dbo.feriado(fecha,nombre) VALUES ('2026-11-16',N'Día de la Revolución (observado)');
INSERT INTO dbo.feriado(fecha,nombre) VALUES ('2026-12-25',N'Navidad');
INSERT INTO dbo.feriado(fecha,nombre) VALUES ('2027-01-01',N'Año Nuevo');
INSERT INTO dbo.parametro(clave,valor,descripcion) VALUES ('PLAZO_PAGO_HORAS','8',N'Horas para pagar una cita antes de cancelarse automáticamente');
INSERT INTO dbo.parametro(clave,valor,descripcion) VALUES ('ANTICIPACION_MIN_HORAS','48',N'Anticipación mínima para agendar (2 días)');
INSERT INTO dbo.parametro(clave,valor,descripcion) VALUES ('ANTICIPACION_MAX_MESES','3',N'Anticipación máxima para agendar');
INSERT INTO dbo.parametro(clave,valor,descripcion) VALUES ('DIAS_HABILES_REEMBOLSO_100','3',N'Días hábiles o más: reembolso 100 %');
INSERT INTO dbo.parametro(clave,valor,descripcion) VALUES ('DIAS_HABILES_REEMBOLSO_50','2',N'Días hábiles exactos: reembolso 50 %');
INSERT INTO dbo.parametro(clave,valor,descripcion) VALUES ('DURACION_CONSULTA_MIN','30',N'Duración de cada cita en minutos');
GO
-- ===== Horarios libres de un doctor en una fecha =====
-- DECLARE @doctor VARCHAR(8)='D1', @fecha DATE='2026-11-04', @ahora DATETIME2(0)='2026-11-02T10:00:00';
-- WITH franja(inicio, fin_turno) AS (
--   SELECT CAST(CONCAT(@fecha,' ',t.hora_inicio) AS DATETIME2(0)), CAST(CONCAT(@fecha,' ',t.hora_fin) AS DATETIME2(0))
--   FROM dbo.doctor d JOIN dbo.turno t ON t.codigo=d.turno JOIN dbo.doctor_dia dd ON dd.doctor_id=d.id
--   WHERE d.id=@doctor AND d.activo=1 AND dd.dia_semana=((DATEPART(WEEKDAY,@fecha)+@@DATEFIRST-2)%7)+1
--   UNION ALL SELECT DATEADD(MINUTE,30,inicio), fin_turno FROM franja WHERE DATEADD(MINUTE,60,inicio)<=fin_turno)
-- SELECT inicio FROM franja f
-- WHERE inicio>=DATEADD(HOUR,48,@ahora) AND inicio<=DATEADD(MONTH,3,@ahora)
--   AND NOT EXISTS(SELECT 1 FROM dbo.cita c WHERE c.doctor_id=@doctor AND c.inicio=f.inicio AND c.estatus IN ('AGENDADA_PENDIENTE_PAGO','PAGADA_PENDIENTE_ATENDER'))
--   AND (SELECT COUNT(*) FROM dbo.cita c WHERE c.inicio=f.inicio AND c.estatus IN ('AGENDADA_PENDIENTE_PAGO','PAGADA_PENDIENTE_ATENDER')) < (SELECT COUNT(*) FROM dbo.consultorio WHERE activo=1)
-- ORDER BY inicio;
