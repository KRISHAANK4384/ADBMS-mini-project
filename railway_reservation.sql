-- Railway Reservation System mini project (Oracle Database)
-- Run this script in a fresh Oracle schema using SQL Developer or SQL*Plus.

SET SERVEROUTPUT ON;

CREATE TABLE trains (
    train_id           NUMBER PRIMARY KEY,
    train_name         VARCHAR2(80) NOT NULL,
    source_station     VARCHAR2(60) NOT NULL,
    destination_station VARCHAR2(60) NOT NULL,
    journey_date       DATE NOT NULL,
    total_seats        NUMBER(4) NOT NULL CHECK (total_seats > 0),
    CHECK (source_station <> destination_station)
);

CREATE TABLE passengers (
    passenger_id NUMBER PRIMARY KEY,
    full_name    VARCHAR2(100) NOT NULL,
    age          NUMBER(3) NOT NULL CHECK (age BETWEEN 1 AND 120),
    phone        VARCHAR2(20) NOT NULL
);

CREATE TABLE reservations (
    reservation_id NUMBER PRIMARY KEY,
    passenger_id   NUMBER NOT NULL REFERENCES passengers(passenger_id),
    train_id       NUMBER NOT NULL REFERENCES trains(train_id),
    booking_date   DATE DEFAULT SYSDATE NOT NULL,
    seat_number    NUMBER(4) NOT NULL,
    status         VARCHAR2(10) DEFAULT 'CONFIRMED' NOT NULL
                   CHECK (status IN ('CONFIRMED', 'CANCELLED'))
);

CREATE SEQUENCE passenger_seq START WITH 1 INCREMENT BY 1;
CREATE SEQUENCE reservation_seq START WITH 1 INCREMENT BY 1;

-- Package groups the system's reservation operations and availability function.
CREATE OR REPLACE PACKAGE railway_pkg AS
    FUNCTION seats_available(p_train_id NUMBER) RETURN NUMBER;

    PROCEDURE book_ticket(
        p_train_id     IN  NUMBER,
        p_full_name    IN  VARCHAR2,
        p_age          IN  NUMBER,
        p_phone        IN  VARCHAR2,
        p_reservation_id OUT NUMBER
    );

    PROCEDURE cancel_ticket(p_reservation_id IN NUMBER);
END railway_pkg;
/

CREATE OR REPLACE PACKAGE BODY railway_pkg AS
    FUNCTION seats_available(p_train_id NUMBER) RETURN NUMBER IS
        v_total NUMBER;
        v_booked NUMBER;
    BEGIN
        SELECT total_seats INTO v_total
          FROM trains WHERE train_id = p_train_id;

        SELECT COUNT(*) INTO v_booked
          FROM reservations
         WHERE train_id = p_train_id AND status = 'CONFIRMED';

        RETURN v_total - v_booked;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            RAISE_APPLICATION_ERROR(-20001, 'Train was not found.');
    END seats_available;

    PROCEDURE book_ticket(
        p_train_id       IN  NUMBER,
        p_full_name      IN  VARCHAR2,
        p_age            IN  NUMBER,
        p_phone          IN  VARCHAR2,
        p_reservation_id OUT NUMBER
    ) IS
        v_total_seats NUMBER;
        v_seat_number NUMBER;
        v_passenger_id NUMBER;
    BEGIN
        -- Lock the train row so two sessions cannot book its last seat together.
        SELECT total_seats INTO v_total_seats
          FROM trains WHERE train_id = p_train_id
          FOR UPDATE;

        IF seats_available(p_train_id) <= 0 THEN
            RAISE_APPLICATION_ERROR(-20002, 'No seats are available on this train.');
        END IF;

        SELECT passenger_seq.NEXTVAL INTO v_passenger_id FROM dual;
        SELECT MIN(seat_no) INTO v_seat_number
          FROM (
                SELECT LEVEL AS seat_no
                  FROM dual
                CONNECT BY LEVEL <= v_total_seats
               ) seats
         WHERE NOT EXISTS (
                SELECT 1
                  FROM reservations r
                 WHERE r.train_id = p_train_id
                   AND r.seat_number = seats.seat_no
                   AND r.status = 'CONFIRMED'
               );

        INSERT INTO passengers (passenger_id, full_name, age, phone)
        VALUES (v_passenger_id, p_full_name, p_age, p_phone);

        p_reservation_id := reservation_seq.NEXTVAL;
        INSERT INTO reservations
            (reservation_id, passenger_id, train_id, seat_number, status)
        VALUES
            (p_reservation_id, v_passenger_id, p_train_id, v_seat_number, 'CONFIRMED');

        COMMIT;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(-20001, 'Train was not found.');
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END book_ticket;

    PROCEDURE cancel_ticket(p_reservation_id IN NUMBER) IS
    BEGIN
        UPDATE reservations
           SET status = 'CANCELLED'
         WHERE reservation_id = p_reservation_id AND status = 'CONFIRMED';

        IF SQL%ROWCOUNT = 0 THEN
            RAISE_APPLICATION_ERROR(-20003, 'Active reservation was not found.');
        END IF;

        COMMIT;
    EXCEPTION
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END cancel_ticket;
END railway_pkg;
/

-- Sample train data. Dates are relative to the day this script is run.
INSERT INTO trains VALUES
    (101, 'Deccan Express', 'Pune', 'Mumbai', TRUNC(SYSDATE) + 1, 3);
INSERT INTO trains VALUES
    (102, 'Coastal Mail', 'Chennai', 'Bengaluru', TRUNC(SYSDATE) + 2, 5);
COMMIT;

-- Example booking. Save the printed reservation number to cancel it later.
DECLARE
    v_reservation_id NUMBER;
BEGIN
    railway_pkg.book_ticket(101, 'Aarav Sharma', 18, '9876543210', v_reservation_id);
    DBMS_OUTPUT.PUT_LINE('Booking successful. Reservation ID: ' || v_reservation_id);
    DBMS_OUTPUT.PUT_LINE('Seats left on train 101: ' || railway_pkg.seats_available(101));
END;
/

-- View current bookings:
-- SELECT r.reservation_id, p.full_name, t.train_name, t.journey_date,
--        r.seat_number, r.status
--   FROM reservations r
--   JOIN passengers p ON p.passenger_id = r.passenger_id
--   JOIN trains t ON t.train_id = r.train_id
--  ORDER BY r.reservation_id;
-- Cancel a booking by running: BEGIN railway_pkg.cancel_ticket(1); END; /
