//! Language codes: the settings and macOS use two letters ("tr"), Jellyfin most often three ("tur").

/// ISO 639-1 code followed by its ISO 639-2 one.
const ISO_639: &str = "aa aar,ab abk,ae ave,af afr,ak aka,am amh,an arg,ar ara,as asm,av ava,ay aym,az aze,ba bak,\
be bel,bg bul,bi bis,bm bam,bn ben,bo bod,br bre,bs bos,ca cat,ce che,ch cha,co cos,cr cre,cs ces,cu chu,cv chv,\
cy cym,da dan,de deu,dv div,dz dzo,ee ewe,el ell,en eng,eo epo,es spa,et est,eu eus,fa fas,ff ful,fi fin,fj fij,\
fo fao,fr fra,fy fry,ga gle,gd gla,gl glg,gn grn,gu guj,gv glv,ha hau,he heb,hi hin,ho hmo,hr hrv,ht hat,hu hun,\
hy hye,hz her,ia ina,id ind,ie ile,ig ibo,ii iii,ik ipk,io ido,is isl,it ita,iu iku,ja jpn,jv jav,ka kat,kg kon,\
ki kik,kj kua,kk kaz,kl kal,km khm,kn kan,ko kor,kr kau,ks kas,ku kur,kv kom,kw cor,ky kir,la lat,lb ltz,lg lug,\
li lim,ln lin,lo lao,lt lit,lu lub,lv lav,mg mlg,mh mah,mi mri,mk mkd,ml mal,mn mon,mr mar,ms msa,mt mlt,my mya,\
na nau,nb nob,nd nde,ne nep,ng ndo,nl nld,nn nno,no nor,nr nbl,nv nav,ny nya,oc oci,oj oji,om orm,or ori,os oss,\
pa pan,pi pli,pl pol,ps pus,pt por,qu que,rm roh,rn run,ro ron,ru rus,rw kin,sa san,sc srd,sd snd,se sme,sg sag,\
si sin,sk slk,sl slv,sm smo,sn sna,so som,sq sqi,sr srp,ss ssw,st sot,su sun,sv swe,sw swa,ta tam,te tel,tg tgk,\
th tha,ti tir,tk tuk,tn tsn,to ton,tr tur,ts tso,tt tat,tw twi,ty tah,ug uig,uk ukr,ur urd,uz uzb,ve ven,vi vie,\
vo vol,wa wln,wo wol,xh xho,yi yid,yo yor,za zha,zh zho,zu zul";

/// The languages that have a second ("bibliographic") ISO 639-2 code, the one Jellyfin stores ("fre", "ger"…).
const BIBLIOGRAPHIC: &str = "bo tib,cs cze,cy wel,de ger,el gre,eu baq,fa per,fr fre,hy arm,is ice,ka geo,mi mao,\
mk mac,ms may,my bur,nl dut,ro rum,sk slo,sq alb,zh chi";

/// One form per language, whatever the code received: "tur", "tr", "TR" → "tr"; "pt-BR" → "pt". An unknown code stays
/// as it is.
fn normalized(code: &str) -> String {
    let code = code.trim().to_ascii_lowercase();
    let base = code.split(['-', '_']).next().unwrap_or_default();
    [ISO_639, BIBLIOGRAPHIC]
        .iter()
        .flat_map(|table| table.split(','))
        .filter_map(|pair| pair.split_once(' '))
        .find(|(_, three)| *three == base)
        .map_or(base, |(two, _)| two)
        .to_string()
}

/// Do these two codes name the same language?
pub(crate) fn same_language(a: &str, b: &str) -> bool {
    let a = normalized(a);
    !a.is_empty() && a == normalized(b)
}

/// Code to give to the server: the three letters it uses itself ("fr" → "fre"). An unknown code stays as it is.
pub(crate) fn for_server(code: &str) -> String {
    let two = normalized(code);
    [BIBLIOGRAPHIC, ISO_639]
        .iter()
        .flat_map(|table| table.split(','))
        .filter_map(|pair| pair.split_once(' '))
        .find(|(short, _)| *short == two)
        .map_or(two.clone(), |(_, three)| three.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn two_and_three_letter_codes_name_the_same_language() {
        for (two, three) in [
            ("tr", "tur"),
            ("es", "spa"),
            ("ja", "jpn"),
            ("pt", "por"),
            ("de", "ger"),
            ("de", "deu"),
            ("zh", "chi"),
            ("zh", "zho"),
            ("fr", "fre"),
            ("fr", "fra"),
            ("en", "eng"),
        ] {
            assert!(same_language(two, three), "{two} / {three}");
        }
        assert!(same_language("pt-BR", "POR"));
        assert!(same_language("fil", "fil"), "code outside the table");
    }

    #[test]
    fn the_server_gets_its_own_codes() {
        for (code, expected) in [
            ("fr", "fre"),
            ("deu", "ger"),
            ("tr", "tur"),
            ("en-US", "eng"),
            ("fil", "fil"),
        ] {
            assert_eq!(for_server(code), expected);
        }
    }

    #[test]
    fn different_languages_are_not_mixed_up() {
        assert!(!same_language("es", "est"), "Spanish is not Estonian");
        assert!(!same_language("en", "und"));
        assert!(!same_language("", ""));
    }
}
