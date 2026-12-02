package mirai_math

import "core:math"
import "core:testing"

@(private="file")
near :: proc(t:^testing.T,got,want,tolerance:f32,loc:=#caller_location) -> bool {
    return testing.expectf(t,abs(got-want)<=tolerance,"got %v, want %v (within %v)",got,want,tolerance,loc=loc)
}

@(test)
fft_matches_the_discrete_fourier_transform_and_inverts :: proc(t:^testing.T) {
    for n in ([?]int{8,16,256,1024}) {
        f:Fft
        testing.expect_value(t,fft_init(&f,n,context.allocator),nil)
        defer fft_destroy(&f,context.allocator)
        signal:=make([]f32,n,context.temp_allocator)
        for &x,i in signal {x=math.sin(f32(i)*0.37)+f32(i%5)*0.1}
        spectrum:=make([]f32,n+2,context.temp_allocator)
        fft_forward(&f,signal,spectrum)
        for k in ([?]int{0,1,n/4,n/2}) {
            want:complex128
            for x,i in signal {
                angle:=-2*math.PI*f64(k*i)/f64(n)
                want+=complex(f64(x)*math.cos(angle),f64(x)*math.sin(angle))
            }
            near(t,spectrum[2*k],f32(real(want)),1e-3*f32(n))
            near(t,spectrum[2*k+1],f32(imag(want)),1e-3*f32(n))
        }
        back:=make([]f32,n,context.temp_allocator)
        fft_inverse(&f,spectrum,back)
        for x,i in signal {
            if !near(t,back[i],x,1e-4) {break}
        }
    }
}

@(test)
fft_complex_matches_the_discrete_fourier_transform_both_ways :: proc(t:^testing.T) {
    for m in ([?]int{1,2,4,8,64,512}) {
        f:Fft_Complex
        testing.expect_value(t,fft_complex_init(&f,m,context.allocator),nil)
        defer fft_complex_destroy(&f,context.allocator)
        data:=make([]f32,2*m,context.temp_allocator)
        for i in 0..<m {data[2*i],data[2*i+1]=math.sin(f32(i)*0.71)+0.3,math.cos(f32(i)*0.23)-f32(i%3)*0.2}
        original:=make([]f32,2*m,context.temp_allocator)
        copy(original,data)
        for sign in ([?]f32{-1,1}) {
            copy(data,original)
            fft_complex(&f,data,sign)
            for k in 0..<m {
                want:complex128
                for i in 0..<m {
                    angle:=f64(sign)*2*math.PI*f64(k*i)/f64(m)
                    want+=complex(f64(original[2*i]),f64(original[2*i+1]))*complex(math.cos(angle),math.sin(angle))
                }
                near(t,data[2*k],f32(real(want)),1e-4*f32(m))
                near(t,data[2*k+1],f32(imag(want)),1e-4*f32(m))
            }
        }
        // a forward and an inverse: the data times m
        copy(data,original)
        fft_complex(&f,data,-1)
        fft_complex(&f,data,1)
        for x,i in original {
            if !near(t,data[i]/f32(m),x,1e-5) {break}
        }
    }
}

@(test)
fft_refuses_slices_shorter_than_its_size :: proc(t:^testing.T) {
    f:Fft
    testing.expect_value(t,fft_init(&f,16,context.allocator),nil)
    defer fft_destroy(&f,context.allocator)
    signal:[16]f32
    spectrum:[18]f32
    spectrum[0]=7
    testing.expect(t,!fft_forward(&f,signal[:15],spectrum[:]))
    testing.expect(t,!fft_forward(&f,signal[:],spectrum[:17]))
    testing.expect(t,!fft_inverse(&f,spectrum[:],signal[:15]))
    testing.expect_value(t,spectrum[0],7)
    testing.expect(t,!fft_complex(&f.half,signal[:15],1))
    testing.expect(t,fft_forward(&f,signal[:],spectrum[:]))
    testing.expect(t,fft_complex(&f.half,signal[:],1))
}
