package ec.edu.ups.upsglam.comun;

/** Error controlado: se responde al cliente con este código HTTP, código y mensaje. */
public class ApiException extends RuntimeException {
    private final int estadoHttp;
    private final String codigo;

    public ApiException(int estadoHttp, String codigo, String mensaje) {
        super(mensaje);
        this.estadoHttp = estadoHttp;
        this.codigo = codigo;
    }

    public int estadoHttp() { return estadoHttp; }
    public String codigo() { return codigo; }
}
